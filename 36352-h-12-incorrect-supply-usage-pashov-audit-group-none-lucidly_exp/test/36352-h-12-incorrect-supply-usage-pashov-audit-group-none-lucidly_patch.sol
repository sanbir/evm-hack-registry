// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.removeLiquidity snapshots
// the invariant `supply`, lowers it by the burned LP before the loop, and the product reads
// that updated `supply` instead of lp.totalSupply(), as yETH remove_liquidity does and as
// the Pashov recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.sol";

// Patch verification for finding 36352 (Lucidly H-12, incorrect supply usage).
// The control (the short payout and high product on the original code) is the PoC's own
// test, test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36352PatchTest is Test {
    /// Same run, patched pool: the exploit's own check that `supply` was left at 200 fails,
    /// so run() reverts. Replaying the same seed and the same 50 LP burn outside run() pays
    /// the fair 25 of each token and stores a product of 1e18.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Holder holder = e.holder();

        vm.expectRevert(bytes("supply not updated"));
        e.run();

        // The run was rolled back: nothing seeded, nothing paid.
        assertEq(pool.supply(), 0, "run rolled back");
        assertEq(e.token0().balanceOf(address(holder)), 0, "no token0 paid");

        // The same steps run() takes: seed (supply 200, LP 250), then the holder burns 50 LP.
        pool.seed(address(holder));
        holder.pull(pool, 50 ether);

        assertEq(e.token0().balanceOf(address(holder)), 25 ether, "fair token0 is 25, not 20");
        assertEq(e.token1().balanceOf(address(holder)), 25 ether, "fair token1 is 25, not 20");
        assertEq(pool.paid0(), 25 ether, "recorded payout");
        assertEq(pool.storedProd(), 1 ether, "product is 1e18, not 1.5625e18");
        assertEq(pool.supply(), 150 ether, "invariant supply fell by the burned LP");
        assertEq(e.lp().totalSupply(), 200 ether, "LP supply fell by the burn");
        console2.log("patched token0 paid", e.token0().balanceOf(address(holder)));
        console2.log("patched stored product", pool.storedProd());
    }

    /// The patched pool still serves withdrawals: two consecutive burns pay pro rata to the
    /// invariant supply, keep the product at 1e18 on these balanced reserves, and give the
    /// same results as the PoC's yETH-style PoolFixed.
    function test_patched_removalsPayProRataAndMatchYeth() public {
        Asset t0 = new Asset();
        Asset t1 = new Asset();
        LpToken lp = new LpToken();
        Pool pool = new Pool(t0, t1, lp);
        pool.seed(address(this));

        assertEq(pool.removeLiquidity(50 ether, address(this)), 1 ether, "first product");
        assertEq(t0.balanceOf(address(this)), 25 ether, "first token0");
        assertEq(t1.balanceOf(address(this)), 25 ether, "first token1");
        assertEq(pool.supply(), 150 ether, "supply after first");

        // 75 * 30 / 150 = 15 of each token; supply 120 over balance 60 keeps the product at 1e18.
        assertEq(pool.removeLiquidity(30 ether, address(this)), 1 ether, "second product");
        assertEq(t0.balanceOf(address(this)), 40 ether, "token0 after second");
        assertEq(t1.balanceOf(address(this)), 40 ether, "token1 after second");
        assertEq(pool.supply(), 120 ether, "supply after second");
        assertEq(lp.totalSupply(), 170 ether, "LP burned 80");
        assertEq(t0.balanceOf(address(pool)), 60 ether, "pool keeps the rest of token0");

        // Same two burns on PoolFixed (the yETH formula the PoC's control test uses).
        Asset f0 = new Asset();
        Asset f1 = new Asset();
        LpToken flp = new LpToken();
        PoolFixed fixedPool = new PoolFixed(f0, f1, flp);
        fixedPool.seed(address(this));
        fixedPool.removeLiquidity(50 ether, address(this));
        fixedPool.removeLiquidity(30 ether, address(this));
        assertEq(f0.balanceOf(address(this)), t0.balanceOf(address(this)), "same token0 as yETH formula");
        assertEq(fixedPool.storedProd(), pool.storedProd(), "same product as yETH formula");
        assertEq(fixedPool.supply(), pool.supply(), "same supply as yETH formula");
    }
}
