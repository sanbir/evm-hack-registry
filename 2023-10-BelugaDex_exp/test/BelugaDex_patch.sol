// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {ContractTest as BelugaExploit} from "./2023-10-BelugaDex.sol";

// Patch verification for the BelugaDex exploit (Arbitrum, Oct 2023).
//
// The fix (patch/fix.diff): Pool._withdraw() keeps the `enoughCash` flag that
// _withdrawFrom() already computes and reverts with NOT_ENOUGH_CASH when the asset's
// cash cannot pay the withdrawal, the same check withdrawFromOtherAsset() already had.
// Before, a withdrawal from an under-covered asset paid out only the remaining cash but
// burned the full liabilityToBurn, so the attacker could empty USDT's cash while wiping
// almost all of its liability, then swap back into it at a large slippage bonus.
//
// The patched runtime in patch/runtime/<address>.hex is the patched Pool source compiled
// with the on-chain contract's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. The Pool proxy 0x15A024... delegatecalls into that implementation address.
//
// Run: _shared/run_poc.sh 2023-10-BelugaDex_exp --match-path test/BelugaDex_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IAssetMin {
    function cash() external view returns (uint256);
    function liability() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IPoolMin {
    function deposit(address token, uint256 amount, address to, uint256 deadline) external returns (uint256);
    function withdraw(address token, uint256 liquidity, uint256 minimumAmount, address to, uint256 deadline)
        external
        returns (uint256);
    function swap(
        address fromToken,
        address toToken,
        uint256 fromAmount,
        uint256 minimumToAmount,
        address to,
        uint256 deadline
    ) external returns (uint256 actualToAmount, uint256 haircut);
    function quotePotentialWithdraw(address token, uint256 liquidity)
        external
        view
        returns (uint256 amount, uint256 fee, bool enoughCash);
}

contract BelugaDexPatchTest is Test {
    IERC20Min constant USDT = IERC20Min(0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9);
    IERC20Min constant USDCe = IERC20Min(0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8);
    IAssetMin constant USDT_LP = IAssetMin(0xCFf307451E52B7385A7538f4cF4A861C7a60192B);
    IAssetMin constant USDC_LP = IAssetMin(0x7CC32EE9567b48182E5424a2A782b2aa6cD0B37b);
    IPoolMin constant POOL = IPoolMin(0x15A024061c151045ba483e9243291Dee6Ee5fD8A); // proxy
    address constant POOL_IMPL = 0x22D909AbE10Cc2F9FfFA4770d8AdCa0A89493eb0; // verified Pool logic
    string constant PATCHED_RUNTIME = "patch/runtime/0x22d909abe10cc2f9fffa4770d8adca0a89493eb0.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 140_129_166);
        vm.label(address(POOL), "Pool (proxy)");
        vm.label(POOL_IMPL, "Pool (logic)");
        vm.label(address(USDT_LP), "USDT_LP");
        vm.label(address(USDC_LP), "USDC_LP");
    }

    function _applyPatch() internal {
        vm.etch(POOL_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    struct PoolState {
        uint256 usdtHeld;
        uint256 usdceHeld;
        uint256 usdtCash;
        uint256 usdtLiability;
        uint256 usdceCash;
        uint256 usdceLiability;
    }

    function _state() internal view returns (PoolState memory s) {
        s.usdtHeld = USDT.balanceOf(address(USDT_LP));
        s.usdceHeld = USDCe.balanceOf(address(USDC_LP));
        s.usdtCash = USDT_LP.cash();
        s.usdtLiability = USDT_LP.liability();
        s.usdceCash = USDC_LP.cash();
        s.usdceLiability = USDC_LP.liability();
    }

    /// Control: on the original Pool logic the PoC's exploit contract nets ~59.13 ETH,
    /// all of it drained from the two BelugaDex assets.
    function test_vulnerable_poolsDrained() public {
        PoolState memory b = _state();
        BelugaExploit exploit = new BelugaExploit();
        exploit.testExploit();
        PoolState memory a = _state();
        emit log_named_decimal_uint("vulnerable: attacker ETH", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: USDT asset lost", b.usdtHeld - a.usdtHeld, 6);
        emit log_named_decimal_uint("vulnerable: USDC.e asset lost", b.usdceHeld - a.usdceHeld, 6);
        assertGt(address(exploit).balance, 59 ether, "attacker should end with ~59.13 ETH");
        assertGt(b.usdtHeld - a.usdtHeld, 30_000e6, "USDT asset should lose >30k USDT");
        assertGt(b.usdceHeld - a.usdceHeld, 50_000e6, "USDC.e asset should lose >50k USDC.e");
    }

    /// Patched: the same exploit contract and calls. The first withdraw (262,774.94 USDT-LP,
    /// worth more than the USDT cash left after the attacker's swap) now reverts with
    /// NOT_ENOUGH_CASH, the flash loan unwinds, and both assets keep their tokens.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        PoolState memory b = _state();
        BelugaExploit exploit = new BelugaExploit();
        vm.expectRevert(bytes("NOT_ENOUGH_CASH"));
        exploit.testExploit();
        PoolState memory a = _state();
        emit log_named_decimal_uint("patched: attacker ETH", address(exploit).balance, 18);
        emit log_named_decimal_uint("patched: USDT asset holds", a.usdtHeld, 6);
        emit log_named_decimal_uint("patched: USDC.e asset holds", a.usdceHeld, 6);
        assertEq(address(exploit).balance, 0, "attacker gains nothing");
        assertEq(a.usdtHeld, b.usdtHeld, "USDT asset keeps its USDT");
        assertEq(a.usdceHeld, b.usdceHeld, "USDC.e asset keeps its USDC.e");
        assertEq(a.usdtCash, b.usdtCash);
        assertEq(a.usdtLiability, b.usdtLiability);
        assertEq(a.usdceCash, b.usdceCash);
        assertEq(a.usdceLiability, b.usdceLiability);
    }

    /// Patched: an honest LP deposits, a trader swaps, and the LP withdraws in full. The
    /// withdrawal is covered by cash, so it goes through and returns about the deposit.
    function test_patched_depositSwapWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(USDT), alice, 10_000e6);
        deal(address(USDCe), bob, 1_000e6);

        vm.startPrank(alice);
        USDT.approve(address(POOL), type(uint256).max);
        USDT_LP.approve(address(POOL), type(uint256).max);
        uint256 lp = POOL.deposit(address(USDT), 10_000e6, alice, block.timestamp);
        vm.stopPrank();
        assertEq(USDT_LP.balanceOf(alice), lp);

        vm.startPrank(bob);
        USDCe.approve(address(POOL), type(uint256).max);
        (uint256 out,) = POOL.swap(address(USDCe), address(USDT), 1_000e6, 0, bob, block.timestamp);
        vm.stopPrank();
        emit log_named_decimal_uint("patched: bob swapped 1,000 USDC.e for USDT", out, 6);
        assertGt(out, 990e6, "swap still prices near 1:1");
        assertEq(USDT.balanceOf(bob), out);

        uint256 cashBefore = USDT_LP.cash();
        vm.prank(alice);
        uint256 got = POOL.withdraw(address(USDT), lp, 0, alice, block.timestamp);
        emit log_named_decimal_uint("patched: alice withdrew USDT for her 10,000 USDT deposit", got, 6);
        assertEq(USDT.balanceOf(alice), got);
        assertEq(USDT_LP.balanceOf(alice), 0);
        assertEq(cashBefore - USDT_LP.cash(), got, "cash drops by exactly the amount paid");
        assertApproxEqRel(got, 10_000e6, 0.01e18, "withdraw returns ~ the deposit");
    }

    /// Patched: a withdrawal the asset's cash cannot cover reverts instead of paying out the
    /// remaining cash and burning the whole liability; a smaller, covered withdrawal works.
    function test_patched_withdrawBeyondCashReverts() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(USDT), alice, 100_000e6);
        deal(address(USDCe), bob, 150_000e6);

        vm.startPrank(alice);
        USDT.approve(address(POOL), type(uint256).max);
        USDT_LP.approve(address(POOL), type(uint256).max);
        uint256 lp = POOL.deposit(address(USDT), 100_000e6, alice, block.timestamp);
        vm.stopPrank();

        // A large USDC.e -> USDT swap leaves less USDT cash than alice's position is owed.
        vm.startPrank(bob);
        USDCe.approve(address(POOL), type(uint256).max);
        POOL.swap(address(USDCe), address(USDT), 150_000e6, 0, bob, block.timestamp);
        vm.stopPrank();

        (,, bool enough) = POOL.quotePotentialWithdraw(address(USDT), lp);
        assertFalse(enough, "the full position is not covered by cash");
        uint256 liabilityBefore = USDT_LP.liability();
        vm.prank(alice);
        vm.expectRevert(bytes("NOT_ENOUGH_CASH"));
        POOL.withdraw(address(USDT), lp, 0, alice, block.timestamp);
        assertEq(USDT_LP.liability(), liabilityBefore, "no liability burned");

        uint256 part = lp / 4;
        (uint256 quoted,, bool enoughPart) = POOL.quotePotentialWithdraw(address(USDT), part);
        assertTrue(enoughPart, "a quarter of the position is covered");
        vm.prank(alice);
        uint256 got = POOL.withdraw(address(USDT), part, 0, alice, block.timestamp);
        emit log_named_decimal_uint("patched: alice withdrew a covered quarter, USDT", got, 6);
        assertEq(got, quoted);
        assertEq(USDT.balanceOf(alice), got);
        assertGt(got, 0);
    }
}
