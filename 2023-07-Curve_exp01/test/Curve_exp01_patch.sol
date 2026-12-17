// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {CurvePethDrain} from "./Curve_exp01.sol";

// Patch verification for the Curve pETH/ETH pool drain (July 30, 2023, Vyper 0.2.15
// @nonreentrant compiler bug).
//
// The pool 0x9848...85C5 is an EIP-1167 proxy that delegatecalls the StableSwap logic
// 0x6326...B43E. Vyper 0.2.15 gave each of the five `@nonreentrant('lock')` functions its
// own lock slot (add_liquidity 0, exchange 1, remove_liquidity 2, remove_liquidity_imbalance 3,
// remove_liquidity_one_coin 4), so remove_liquidity's lock never stopped a re-entrant
// add_liquidity. The fix is the one Vyper 0.3.1 shipped (one slot per key), applied to the
// deployed runtime by patch/bytecode-patch.py: all five functions check, set and clear slot 0.
// The test etches patch/runtime/<logic>.hex over the logic contract, so the pool that
// delegates to it is fixed.
//
// Run offline: _shared/run_poc.sh 2023-07-Curve_exp01 -vv

interface ICurvePool {
    function add_liquidity(uint256[2] calldata amounts, uint256 min_mint_amount) external payable returns (uint256);
    function remove_liquidity(uint256 burn_amount, uint256[2] calldata min_amounts) external returns (uint256[2] memory);
    function exchange(int128 i, int128 j, uint256 dx, uint256 min_dy) external payable returns (uint256);
    function balances(uint256 i) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function get_virtual_price() external view returns (uint256);
}

interface ITokenMin {
    function balanceOf(address) external view returns (uint256);
}

contract CurveExp01PatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x6326debbaa15bcfe603d831e7d75f4fc10d9b43e.hex";
    address constant LOGIC = 0x6326DEbBAa15bCFE603d831e7D75f4fc10d9B43E;
    ICurvePool constant POOL = ICurvePool(0x9848482da3Ee3076165ce6497eDA906E66bB85C5);
    ITokenMin constant WETH = ITokenMin(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    ITokenMin constant PETH = ITokenMin(0x836A808d4828586A69364065A1e064609F5078c7);

    struct PoolState {
        uint256 ethHeld;
        uint256 bal0;
        uint256 bal1;
        uint256 supply;
        uint256 pethHeld;
    }

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_806_055);
        vm.label(address(POOL), "Curve pETH/ETH pool");
        vm.label(LOGIC, "StableSwap logic (Vyper 0.2.15)");
        vm.label(address(WETH), "WETH");
        vm.label(address(PETH), "pETH");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolState() internal view returns (PoolState memory s) {
        s.ethHeld = address(POOL).balance;
        s.bal0 = POOL.balances(0);
        s.bal1 = POOL.balances(1);
        s.supply = POOL.totalSupply();
        s.pethHeld = PETH.balanceOf(address(POOL));
    }

    /// Control: the attack drains the pool on the original runtime.
    function test_vulnerable_poolDrained() public {
        PoolState memory before = _poolState();
        CurvePethDrain exploit = new CurvePethDrain();
        exploit.run();
        uint256 profit = WETH.balanceOf(address(exploit));
        PoolState memory afterState = _poolState();
        emit log_named_decimal_uint("attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("pool ETH before", before.ethHeld, 18);
        emit log_named_decimal_uint("pool ETH after", afterState.ethHeld, 18);
        assertEq(profit, 6_107_408_695_702_176_366_805, "profit");
        assertLt(afterState.ethHeld, before.ethHeld - 6_000 ether, "pool ETH drained");
    }

    /// The same attack against the patched runtime: the re-entrant add_liquidity hits the
    /// shared lock, remove_liquidity's ETH raw_call fails and the whole flash loan reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        PoolState memory before = _poolState();
        CurvePethDrain exploit = new CurvePethDrain();

        // The lock check is `PUSH1 0 SLOAD PUSH2 0x447a JUMPI`; 0x447a is `revert(0, 0)`, and
        // the empty revert data bubbles up through raw_call, the exploit and Balancer.
        vm.expectRevert(bytes(""));
        exploit.run();

        PoolState memory afterState = _poolState();
        assertEq(WETH.balanceOf(address(exploit)), 0, "no WETH profit");
        assertEq(afterState.ethHeld, before.ethHeld, "pool ETH unchanged");
        assertEq(afterState.bal0, before.bal0, "balances[0] unchanged");
        assertEq(afterState.bal1, before.bal1, "balances[1] unchanged");
        assertEq(afterState.supply, before.supply, "LP supply unchanged");
        assertEq(afterState.pethHeld, before.pethHeld, "pool pETH unchanged");
        assertEq(uint256(vm.load(address(POOL), bytes32(0))), 0, "lock slot clear");
        emit log_named_decimal_uint("pool ETH kept", afterState.ethHeld, 18);
        emit log_named_decimal_uint("pool pETH kept", afterState.pethHeld, 18);
    }

    struct HonestRun {
        uint256 minted;
        uint256 ethOut;
        uint256 pethOut;
        uint256 swapOut;
        uint256 virtualPrice;
    }

    function _honestUser() internal returns (HonestRun memory r) {
        address lp = makeAddr("honest LP");
        vm.deal(lp, 1_000 ether);
        uint256[2] memory amounts = [uint256(100 ether), 0];
        vm.startPrank(lp);
        r.minted = POOL.add_liquidity{value: 100 ether}(amounts, 0);
        uint256 ethBefore = lp.balance;
        uint256[2] memory out = POOL.remove_liquidity(r.minted, [uint256(0), 0]);
        r.ethOut = lp.balance - ethBefore;
        r.pethOut = PETH.balanceOf(lp);
        r.swapOut = POOL.exchange{value: 10 ether}(0, 1, 10 ether, 0);
        vm.stopPrank();
        assertEq(out[0], r.ethOut, "returned ETH amount");
        assertEq(out[1], r.pethOut, "returned pETH amount");
        assertEq(PETH.balanceOf(lp), r.pethOut + r.swapOut, "swap paid pETH");
        assertEq(POOL.balanceOf(lp), 0, "LP burned");
        r.virtualPrice = POOL.get_virtual_price();
    }

    /// Honest add_liquidity / remove_liquidity / exchange (each takes and releases the shared
    /// lock) work on the patched runtime and return exactly what the original runtime returns.
    function test_patched_honestLiquidityAndSwapStillWork() public {
        uint256 snap = vm.snapshotState();
        HonestRun memory orig = _honestUser();
        vm.revertToState(snap);

        _applyPatch();
        HonestRun memory pat = _honestUser();

        assertGt(pat.minted, 0, "LP minted");
        assertEq(pat.minted, orig.minted, "same LP minted");
        assertEq(pat.ethOut, orig.ethOut, "same ETH withdrawn");
        assertEq(pat.pethOut, orig.pethOut, "same pETH withdrawn");
        assertEq(pat.swapOut, orig.swapOut, "same swap output");
        assertEq(pat.virtualPrice, orig.virtualPrice, "same virtual price");
        assertEq(uint256(vm.load(address(POOL), bytes32(0))), 0, "lock released after each call");
        emit log_named_decimal_uint("LP minted for 100 ETH", pat.minted, 18);
        emit log_named_decimal_uint("ETH back on remove_liquidity", pat.ethOut, 18);
        emit log_named_decimal_uint("pETH back on remove_liquidity", pat.pethOut, 18);
        emit log_named_decimal_uint("pETH out for 10 ETH swap", pat.swapOut, 18);
    }
}
