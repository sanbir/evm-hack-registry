// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Distributor.allocate
// scales the active-pumper bonus with denominator 100, the formula ULTI shipped
// on the deployed contract. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou.sol";

// Patch verification for finding 43912 (active pumper bonus divided by 10000).
// The control (the underpayment happens on the original code) is the PoC's own
// test, test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43912PatchTest is Test {
    /// Same run, patched distributor: allocate pays 10300, so the exploit's check
    /// that it got the short 10003 fails and the underpayment is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UltiToken token = e.token();
        Distributor distributor = e.distributor();
        Pumper pumper = e.pumper();

        vm.expectRevert(bytes("paid"));
        e.run();

        // The run was rolled back: the pumper was not paid the short 10003.
        assertEq(token.balanceOf(address(pumper)), 0, "pumper unpaid after revert");
        assertEq(token.balanceOf(address(distributor)), 10300 ether, "distributor still funded");
        assertEq(distributor.lastPaid(), 0, "lastPaid rolled back");
        assertEq(e.shortfall(), 0, "shortfall rolled back");

        // The same state the exploit builds now pays the full 3 percent bonus.
        distributor.setActive(address(pumper));
        uint256 paid = distributor.allocate(address(pumper), 10000 ether);
        assertEq(paid, 10300 ether, "full 3 percent bonus");
        assertEq(distributor.lastPaid(), 10300 ether, "stored");
        assertEq(token.balanceOf(address(pumper)), 10300 ether, "pumper received 10300");
        assertEq(token.balanceOf(address(distributor)), 0, "nothing retained");
    }

    /// The patched distributor still pays an active pumper the 3 percent add-on
    /// and still pays 0 when the contributor is not an active pumper.
    function test_patched_activePumperGetsThreePercent() public {
        UltiToken token = new UltiToken();
        Distributor distributor = new Distributor(token);
        Pumper active = new Pumper();
        Pumper inactive = new Pumper();

        token.mint(address(distributor), 10300 ether + 10000 ether);
        distributor.setActive(address(active));

        uint256 paidActive = distributor.allocate(address(active), 10000 ether);
        assertEq(paidActive, 10300 ether, "active pumper: 10000 * 103 / 100");
        assertEq(token.balanceOf(address(active)), 10300 ether, "active balance");
        assertEq(distributor.lastPaid(), 10300 ether, "lastPaid active");

        uint256 paidInactive = distributor.allocate(address(inactive), 10000 ether);
        assertEq(paidInactive, 0, "inactive contributor gets no bonus branch");
        assertEq(token.balanceOf(address(inactive)), 0, "inactive balance");
        assertEq(token.balanceOf(address(distributor)), 10000 ether, "inactive allocation left in distributor");
    }
}
