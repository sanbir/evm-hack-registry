// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Branch.depositRequest()
// reverts before the transfer when liquidity[id] + amount would exceed capAmount[id]
// (Zokyo's recommendation), and depositCapReached[id] is set once the pool is exactly
// full. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/37518-method-depositrequest-allows-the-last-deposit-to-be-more-tha.sol";

// Patch verification for finding 37518 (Cedro Finance Branch.depositRequest keeps the
// deposit that crosses the cap). The control (the attack succeeds on the original code)
// is the PoC's own test, test/37518-method-depositrequest-allows-the-last-deposit-to-be-more-tha_exp.sol.
//
// Run: forge test --offline -vv
contract Finding37518PatchTest is Test {
    /// Same attack, patched Branch: the 5,000,000 deposit on top of Alice's 990,000
    /// reverts with DepositCapReached, so the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Branch branch = e.branch();
        Matic matic = e.matic();

        vm.expectRevert(abi.encodeWithSelector(Branch.DepositCapReached.selector, "BRANCH", uint256(0)));
        e.run();

        // Nothing above the cap was taken: the branch holds no MATIC and books no liquidity.
        assertEq(branch.liquidity(0), 0, "no liquidity booked");
        assertEq(matic.balanceOf(address(branch)), 0, "no MATIC in custody");
        assertEq(matic.balanceOf(address(e)), 0, "attacker kept nothing to deposit");
        assertFalse(branch.depositCapReached(0), "flag untouched");
    }

    /// The over-cap deposit alone reverts after Alice's 990,000 has been kept, and the
    /// branch never holds more than the cap.
    function test_patched_overCapDepositRevertsAfterAlice() public {
        Exploit e = new Exploit();
        Branch branch = e.branch();
        Matic matic = e.matic();
        Alice alice = e.alice();

        vm.prank(address(e));
        branch.setCap(0, 1_000_000 ether);
        vm.prank(address(e));
        matic.mint(address(alice), 990_000 ether);
        alice.deposit(0, 990_000 ether);
        assertEq(branch.liquidity(0), 990_000 ether, "Alice under the cap");

        vm.prank(address(e));
        matic.mint(address(this), 5_000_000 ether);
        matic.approve(address(branch), 5_000_000 ether);
        vm.expectRevert(abi.encodeWithSelector(Branch.DepositCapReached.selector, "BRANCH", uint256(0)));
        branch.depositRequest(0, 5_000_000 ether);

        assertEq(branch.liquidity(0), 990_000 ether, "liquidity stays 990,000");
        assertEq(matic.balanceOf(address(branch)), 990_000 ether, "custody stays 990,000");
        assertEq(matic.balanceOf(address(this)), 5_000_000 ether, "depositor keeps the 5,000,000");
        assertFalse(branch.depositCapReached(0), "not full yet");
    }

    /// Honest deposits still work up to the cap: the remaining 10,000 fits exactly, the
    /// pool is then reported full, and any further deposit reverts.
    function test_patched_depositsUpToCapStillWork() public {
        Exploit e = new Exploit();
        Branch branch = e.branch();
        Matic matic = e.matic();
        Alice alice = e.alice();

        vm.startPrank(address(e));
        branch.setCap(0, 1_000_000 ether);
        matic.mint(address(alice), 990_000 ether);
        matic.mint(address(this), 10_001 ether);
        vm.stopPrank();

        alice.deposit(0, 990_000 ether);
        matic.approve(address(branch), 10_001 ether);
        branch.depositRequest(0, 10_000 ether);

        assertEq(branch.liquidity(0), 1_000_000 ether, "filled exactly to the cap");
        assertEq(matic.balanceOf(address(branch)), 1_000_000 ether, "custody equals the cap");
        assertTrue(branch.depositCapReached(0), "pool reported full");

        vm.expectRevert(abi.encodeWithSelector(Branch.DepositCapReached.selector, "BRANCH", uint256(0)));
        branch.depositRequest(0, 1 ether);
        assertEq(branch.liquidity(0), 1_000_000 ether, "still at the cap");
    }
}
