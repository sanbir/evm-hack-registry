// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Distributor.distributeFor
// increments nextBlock before the BGT and incentive transfers, as Berachain did when
// it moved _incrementBlock ahead of _distributeFor. Everything else is byte-for-byte
// the vulnerable file, including the Exploit, the armed Hook, and FixedDistributor.
import "../patch/src/test/52869-distributefor-might-be-reentered-leading-to-the-loss-of-bgt.sol";

// Patch verification for finding 52869 (distributeFor reentered before nextBlock increments).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52869-distributefor-might-be-reentered-leading-to-the-loss-of-bgt_exp.sol.
//
// Run offline: cd 52869-distributefor-might-be-reentered-leading-to-the-loss-of-bgt_exp && forge test --offline -vv
contract Finding52869PatchTest is Test {
    /// Same Exploit, patched Distributor: the incentive callback re-enters, the
    /// already-incremented block check reverts, and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bgt bgt = e.bgt();
        Distributor buggy = e.buggy();
        Validator attacker = e.attacker();

        assertEq(bgt.balanceOf(address(buggy)), e.POOL(), "setup: pool funded");
        assertEq(bgt.balanceOf(address(attacker)), 0, "setup: validator empty");

        vm.expectRevert(bytes("block"));
        e.run();

        assertEq(bgt.balanceOf(address(buggy)), e.POOL(), "pool intact");
        assertEq(bgt.balanceOf(address(attacker)), 0, "validator got nothing");
        assertEq(buggy.nextBlock(), 1, "block not consumed");
        assertEq(e.drained(), 0, "run rolled back");

        console2.log("distributor BGT after blocked run", bgt.balanceOf(address(buggy)));
        console2.log("validator BGT after blocked run", bgt.balanceOf(address(attacker)));
    }

    /// An honest distributeFor still pays one block: 100 BGT to the validator,
    /// nextBlock advances, and a second call for the same actionable window reverts.
    function test_patched_distributeForPaysOnce() public {
        Bgt bgt = new Bgt();
        Hook hook = new Hook(address(bgt));
        Validator validator = new Validator();
        Distributor dist = new Distributor(address(bgt), address(hook), address(validator));
        bgt.mint(address(dist), 500 ether);

        dist.distributeFor();

        assertEq(bgt.balanceOf(address(validator)), 100 ether, "one payment");
        assertEq(bgt.balanceOf(address(dist)), 400 ether, "rest stays");
        assertEq(dist.nextBlock(), 2, "block advanced");

        vm.expectRevert(bytes("block"));
        dist.distributeFor();

        assertEq(bgt.balanceOf(address(validator)), 100 ether, "no second payment");
        assertEq(bgt.balanceOf(address(dist)), 400 ether, "pool unchanged");

        console2.log("honest validator paid", bgt.balanceOf(address(validator)));
        console2.log("distributor remaining", bgt.balanceOf(address(dist)));
    }
}
