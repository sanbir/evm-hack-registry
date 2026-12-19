// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BunniPool locks
// deposit and withdraw for the duration of fulfillOrder, the rebalance lock
// Bunni shipped for Pashov C-03. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43542-c-03-fulfiller-can-arbitrate-the-rebalancing-process-interac.sol";

/// Honest fulfiller: hedges tokenIn 1:1 and returns the consideration without
/// depositing while the pool is still mid-rebalance.
contract HonestFulfiller {
    Erc20 public t0;
    Erc20 public t1;
    Desk public desk;
    BunniPool public pool;
    uint256 public k;

    constructor(Erc20 _t0, Erc20 _t1, Desk _desk, BunniPool _pool, uint256 _k) {
        t0 = _t0;
        t1 = _t1;
        desk = _desk;
        pool = _pool;
        k = _k;
        t0.approve(address(_pool), type(uint256).max);
        t1.approve(address(_desk), type(uint256).max);
    }

    function sourceConsideration(uint256 amountOut) external returns (uint256) {
        desk.take(t1, t0, k);
        return amountOut;
    }
}

// Patch verification for finding 43542 (deposit during Flood fulfillOrder).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43542-c-03-fulfiller-can-arbitrate-the-rebalancing-process-interac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43542PatchTest is Test {
    /// Same attack, patched pool: deposit inside sourceConsideration reverts, so
    /// the 150 extraction never happens and the pool keeps its 1200/1200 seed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BunniPool pool = e.pool();
        Erc20 t0 = e.t0();
        Erc20 t1 = e.t1();

        assertEq(pool.r0(), 1200 ether, "setup r0");
        assertEq(pool.r1(), 1200 ether, "setup r1");
        assertEq(pool.totalShares(), 1200 ether, "setup shares");
        uint256 before0 = t0.balanceOf(address(e));
        uint256 before1 = t1.balanceOf(address(e));

        vm.expectRevert(bytes("REENTRANCY"));
        e.run();

        assertEq(pool.r0(), 1200 ether, "pool keeps token0");
        assertEq(pool.r1(), 1200 ether, "pool keeps token1");
        assertEq(pool.totalShares(), 1200 ether, "no extra shares");
        assertEq(pool.sharesOf(address(e)), 0, "fulfiller minted nothing");
        assertEq(t0.balanceOf(address(e)), before0, "fulfiller token0 unchanged");
        assertEq(t1.balanceOf(address(e)), before1, "fulfiller token1 unchanged");
        assertEq(t0.balanceOf(address(pool)), 1200 ether, "pool token0 intact");
        assertEq(t1.balanceOf(address(pool)), 1200 ether, "pool token1 intact");
    }

    /// Honest users can still deposit, withdraw, and rebalance. A deposit made
    /// after fulfillOrder returns is priced on the post-trade reserves.
    function test_patched_depositWithdrawAndRebalanceStillWork() public {
        Erc20 t0 = new Erc20("T0");
        Erc20 t1 = new Erc20("T1");
        Desk desk = new Desk();
        BunniPool pool = new BunniPool(t0, t1);
        uint256 R = 1200 ether;
        uint256 K = 600 ether;
        uint256 D = 300 ether;

        t0.mint(address(this), R + D + K);
        t1.mint(address(this), R + D);
        t0.mint(address(desk), K);
        t0.approve(address(pool), type(uint256).max);
        t1.approve(address(pool), type(uint256).max);
        pool.seed(R);

        uint256 minted = pool.deposit(D, D);
        assertEq(minted, D, "fair shares on a balanced pool");
        assertEq(pool.sharesOf(address(this)), D, "shares credited");
        (uint256 o0, uint256 o1) = pool.withdraw();
        assertEq(o0, D, "token0 returned");
        assertEq(o1, D, "token1 returned");

        HonestFulfiller fulfiller = new HonestFulfiller(t0, t1, desk, pool, K);
        t0.mint(address(fulfiller), K);
        pool.fulfillOrder(address(fulfiller), K, K);
        assertEq(pool.r0(), R + K, "tokenOut credited");
        assertEq(pool.r1(), R - K, "tokenIn removed");

        uint256 start0 = t0.balanceOf(address(this));
        uint256 start1 = t1.balanceOf(address(this));
        uint256 mintedAfter = pool.deposit(D, D);
        assertEq(mintedAfter, 300 ether, "deposit after rebalance still mints");
        pool.withdraw();
        uint256 end0 = t0.balanceOf(address(this));
        uint256 end1 = t1.balanceOf(address(this));
        assertEq(end0 + end1, start0 + start1, "round trip after rebalance is value-neutral");
    }
}
