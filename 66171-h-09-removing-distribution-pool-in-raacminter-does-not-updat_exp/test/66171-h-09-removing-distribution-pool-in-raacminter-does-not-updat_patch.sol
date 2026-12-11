// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Minter.removeDistributionPool
// subtracts poolInfo[pool].weight from totalWeight before it deletes poolInfo[pool], as the
// Pashov review recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat.sol";

// Patch verification for finding 66171 (RAACMinter.removeDistributionPool leaves totalWeight
// unchanged). The control (the stale total on the original code) is the PoC's own test,
// test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66171PatchTest is Test {
    /// Same run, patched minter: removing pool B reduces totalWeight to 50, so the exploit's
    /// check that the total stayed 100 fails and the run is rolled back. Then the updater's
    /// removal and the 100 RAAC mint are replayed on the patched code: pool A is paid all 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Minter minter = e.minter();
        ERC20 token = e.token();
        address poolA = address(e.poolA());
        address poolB = address(e.poolB());

        vm.expectRevert(bytes("weight stayed 100"));
        e.run();

        // The run was rolled back: B is still registered, nothing was paid out.
        assertEq(minter.totalWeight(), 100, "rolled back");
        assertEq(token.balanceOf(poolA), 0, "A not paid yet");
        assertEq(token.balanceOf(address(minter)), 100 ether, "mint still in the minter");

        // The same removal and mint the exploit performs, by the same updater (the Exploit).
        vm.prank(address(e));
        minter.removeDistributionPool(poolB);
        assertEq(minter.totalWeight(), 50, "B's weight is removed from the total");
        (uint256 wB, bool existsB) = minter.poolInfo(poolB);
        assertEq(wB, 0, "B deleted");
        assertFalse(existsB, "B gone");

        minter.processMintedRewards(100 ether);
        assertEq(token.balanceOf(poolA), 100 ether, "A is paid the whole mint");
        assertEq(token.balanceOf(address(minter)), 0, "nothing stranded in the minter");
        assertEq(token.balanceOf(poolB), 0, "removed pool gets nothing");
        assertEq(minter.paid(), 100 ether, "all 100 distributed");
        console2.log("patched: A paid (wei)", token.balanceOf(poolA));
        console2.log("patched: left in minter (wei)", token.balanceOf(address(minter)));
    }

    /// The patched removal still works for honest use: with three pools (50/30/20) removing the
    /// middle one leaves 70, a mint of 70 RAAC is split 50/20 with nothing left over, removing
    /// the remaining pools brings the total to 0, and the existing guards still apply.
    function test_patched_removeKeepsWeightsConsistent() public {
        ERC20 token = new ERC20();
        Pool a = new Pool();
        Pool b = new Pool();
        Pool c = new Pool();
        address updater = address(0xBEEF);
        Minter m = new Minter(token, updater, false); // the patched (former vulnerable) branch
        m.addPool(address(a), 50);
        m.addPool(address(b), 30);
        m.addPool(address(c), 20);
        assertEq(m.totalWeight(), 100, "sum of weights");

        vm.expectRevert(bytes("updater"));
        m.removeDistributionPool(address(b));

        vm.prank(updater);
        m.removeDistributionPool(address(b));
        assertEq(m.totalWeight(), 70, "50 + 20");

        vm.prank(updater);
        vm.expectRevert(PoolDoesNotExist.selector);
        m.removeDistributionPool(address(b));

        token.mint(address(m), 70 ether);
        m.processMintedRewards(70 ether);
        assertEq(token.balanceOf(address(a)), 50 ether, "A by weight");
        assertEq(token.balanceOf(address(c)), 20 ether, "C by weight");
        assertEq(token.balanceOf(address(b)), 0, "removed B gets nothing");
        assertEq(token.balanceOf(address(m)), 0, "mint fully distributed");
        assertEq(m.paid(), 70 ether, "paid");

        vm.startPrank(updater);
        m.removeDistributionPool(address(a));
        m.removeDistributionPool(address(c));
        vm.stopPrank();
        assertEq(m.totalWeight(), 0, "no weight left once every pool is removed");
    }
}
