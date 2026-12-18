// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {AttackContract} from "./Unilend_exp.sol";

// Patch verification for the UniLend V2 USDC/stETH pool (Jan 2025).
//
// The fix (patch/fix.diff): redeemUnderlying() and redeem() transfer the withdrawn
// tokens first and run the health-factor check afterwards. The check prices the
// remaining lend shares from balanceOf(pool); before the fix it ran while the
// withdrawn amount was still in the pool, so after the attacker's 60M USDC shares
// were burned its small leftover USDC lend looked worth millions.
// The patched runtime in patch/runtime/<address>.hex is the patched UnilendV2Pool
// source compiled with the on-chain contract's exact settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. The pool at 0x4E34... is an EIP-1167 clone that
// delegatecalls into that logic address.
//
// Run: _shared/run_poc.sh 2025-01-Unilend_exp --match-path test/Unilend_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IERC721Min {
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
}

interface ICore {
    function lend(address _pool, int256 _amount) external returns (int256 mintedTokens);
    function borrow(address _pool, int256 _amount, uint256 _collateral_ammount, address _recipient) external;
    function redeemUnderlying(address _pool, int256 _amount, address _receiver) external returns (int256);
}

interface IPoolView {
    function userBalanceOftoken0(uint256 _nftID) external view returns (uint256 _lendBalance0, uint256 _borrowBalance0);
    function userBalanceOftoken1(uint256 _nftID) external view returns (uint256 _lendBalance1, uint256 _borrowBalance1);
}

contract UnilendPatchTest is Test {
    address constant POOL = 0x4E34DD25Dbd367B1bF82E1B5527DBbE799fAD0d0; // EIP-1167 clone (USDC/stETH)
    address constant LOGIC = 0xc86D2555F8c360D3C5E8e4364F42c1f2d169330E; // UnilendV2Pool logic
    ICore constant CORE = ICore(0x7f2E24D2394f2bdabb464B888cb02EbA6d15B958);
    address constant POSITION = 0xc45e4aE09c772D143677280f0a764f34F497677a;
    address constant HOLDER = 0x6a1F503bfEc09b6A5D3eFdDDea8BA9dCeb9ec2d1; // pre-funded position #115
    address constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20Min constant STETH = IERC20Min(0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84);
    string constant PATCHED_RUNTIME = "patch/runtime/0xc86d2555f8c360d3c5e8e4364f42c1f2d169330e.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 21_608_004 - 1);
        vm.label(POOL, "UnilendV2Pool (clone)");
        vm.label(LOGIC, "UnilendV2Pool logic");
        vm.label(address(CORE), "UnilendV2Core");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's own attack contract, set up as in Unilend.testExploit(): position #115 is
    /// moved into it from the historical holder. Profit goes to its deployer (this test).
    /// Deployed with CREATE2: the fork state already has code at this test's first CREATE
    /// address (the original testExploit() fails with CreateCollision for that reason).
    function _deployAttack() internal returns (AttackContract attack) {
        attack = new AttackContract{salt: keccak256("unilend-patch")}();
        vm.prank(HOLDER);
        IERC721Min(POSITION).safeTransferFrom(HOLDER, address(attack), 115);
    }

    /// Control: on the original code the attack takes the pool's whole stETH side.
    function test_vulnerable_exploitDrainsStETH() public {
        uint256 poolStEthBefore = STETH.balanceOf(POOL);
        uint256 poolUsdcBefore = USDC.balanceOf(POOL);
        AttackContract attack = _deployAttack();
        attack.attack();
        uint256 gain = STETH.balanceOf(address(this));
        emit log_named_decimal_uint("vulnerable: pool stETH before", poolStEthBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool stETH after", STETH.balanceOf(POOL), 18);
        emit log_named_decimal_uint("vulnerable: attacker stETH gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: pool USDC before", poolUsdcBefore, 6);
        emit log_named_decimal_uint("vulnerable: pool USDC after", USDC.balanceOf(POOL), 6);
        assertGt(gain, 60 ether, "vulnerable pool should lose ~60.67 stETH");
        assertLt(STETH.balanceOf(POOL), 1e6, "vulnerable pool's stETH side should be empty");
    }

    /// The patched pool: the same attack reverts at the USDC withdrawal and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolStEthBefore = STETH.balanceOf(POOL);
        uint256 poolUsdcBefore = USDC.balanceOf(POOL);
        (uint256 lend0Before,) = IPoolView(POOL).userBalanceOftoken0(115);
        AttackContract attack = _deployAttack();

        vm.expectRevert(bytes("Low Ltv HealthFactor1"));
        attack.attack();

        (uint256 lend0After, uint256 borrow0After) = IPoolView(POOL).userBalanceOftoken0(115);
        (, uint256 borrow1After) = IPoolView(POOL).userBalanceOftoken1(115);
        emit log_named_decimal_uint("patched: position #115 USDC lend (pre-attack)", lend0Before, 6);
        emit log_named_decimal_uint("patched: pool stETH before", poolStEthBefore, 18);
        emit log_named_decimal_uint("patched: pool stETH after", STETH.balanceOf(POOL), 18);
        emit log_named_decimal_uint("patched: attacker stETH", STETH.balanceOf(address(this)), 18);
        assertEq(STETH.balanceOf(address(this)), 0, "attacker gets no stETH");
        assertEq(STETH.balanceOf(address(attack)), 0, "attack contract holds no stETH");
        assertEq(STETH.balanceOf(POOL), poolStEthBefore, "pool keeps its stETH");
        assertEq(USDC.balanceOf(POOL), poolUsdcBefore, "pool keeps its USDC");
        assertEq(lend0After, lend0Before, "position #115 unchanged");
        assertEq(borrow0After, 0, "no USDC debt");
        assertEq(borrow1After, 0, "no stETH debt left behind");
    }

    /// The patch keeps lending working: a real borrower can borrow against USDC, withdraw
    /// the part of its collateral the debt does not need, and is refused the rest.
    function test_patched_borrowerCanOnlyWithdrawFreeCollateral() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.prank(MORPHO);
        USDC.transfer(alice, 1_000_000e6);

        vm.startPrank(alice);
        USDC.approve(address(CORE), type(uint256).max);
        CORE.lend(POOL, -int256(1_000_000e6));
        CORE.borrow(POOL, int256(5 ether), 0, alice);
        assertApproxEqAbs(STETH.balanceOf(alice), 5 ether, 2, "borrowed 5 stETH");

        // Taking all the collateral back while 5 stETH is owed must fail.
        vm.expectRevert(bytes("Low Ltv HealthFactor1"));
        CORE.redeemUnderlying(POOL, -int256(1_000_000e6), alice);

        // Withdrawing half (500k USDC still backs ~$16K of stETH) works and pays exactly.
        CORE.redeemUnderlying(POOL, -int256(500_000e6), alice);
        vm.stopPrank();
        assertEq(USDC.balanceOf(alice), 500_000e6, "alice got 500k USDC back");
        emit log_named_decimal_uint("patched: alice USDC after partial withdrawal", USDC.balanceOf(alice), 6);
    }

    /// A plain lender with no debt deposits stETH and withdraws it again in full.
    function test_patched_lenderCanWithdraw() public {
        _applyPatch();
        address bob = makeAddr("bob");
        vm.prank(0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0); // wstETH holds stETH
        STETH.transfer(bob, 10 ether);
        uint256 bobStEth = STETH.balanceOf(bob);

        vm.startPrank(bob);
        STETH.approve(address(CORE), type(uint256).max);
        CORE.lend(POOL, int256(bobStEth));
        uint256 poolBefore = STETH.balanceOf(POOL);
        CORE.redeemUnderlying(POOL, int256(bobStEth - 10), bob); // share rounding leaves dust
        vm.stopPrank();
        assertApproxEqAbs(STETH.balanceOf(bob), bobStEth - 10, 3, "bob got his stETH back");
        assertApproxEqAbs(STETH.balanceOf(POOL), poolBefore - (bobStEth - 10), 3, "pool paid exactly that");
    }
}
