// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CreditBonds.sendToVault()
// subtracts the spent amount from totalCreditPerEpoch, the fix Abacus shipped after
// OtterSec's report. Everything else is the vulnerable file, including the Exploit and
// the attack it runs.
import {
    Exploit,
    CreditBonds,
    Payer,
    VaultSink
} from "../patch/src/test/48699-dos-by-draining-creditsbonds-using-clearunusedbond-ottersec.sol";

// Patch verification for finding 48699 (clearUnusedBond pays credit already sent to the vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48699-dos-by-draining-creditsbonds-using-clearunusedbond-ottersec_exp.sol.
//
// Run offline: forge test --offline -vv
contract CreditBondsPatchTest is Test {
    receive() external payable {}

    /// Same attack, patched CreditBonds: clearing epoch 1 pays nothing, so the run's
    /// "cleared 200 of already-spent credit" check fails and the whole run reverts.
    /// Replaying the same steps one by one shows B's 300 ETH stays and can be spent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Payer payerA = e.payerA();
        Payer payerB = e.payerB();
        CreditBonds bonds = e.bonds();
        VaultSink vault = e.vault();
        vm.deal(address(payerA), 200 ether);
        vm.deal(address(payerB), 300 ether);

        vm.expectRevert(bytes("cleared 200 of already-spent credit"));
        e.run();
        assertEq(address(e).balance, 0, "attacker got nothing");
        assertEq(address(payerA).balance, 200 ether, "A untouched");
        assertEq(address(payerB).balance, 300 ether, "B untouched");

        // The same sequence, step by step, without the exploit's final asserts.
        payerA.bond(bonds);
        bonds.rollEpoch();
        payerA.use(bonds);
        assertEq(bonds.totalCreditPerEpoch(1), 0, "A's spent 200 left the epoch-1 total");
        payerB.bond(bonds);
        bonds.rollEpoch();

        uint256 before = address(this).balance;
        bonds.clearUnusedBond(1);
        assertEq(address(this).balance - before, 0, "clear pays nothing: epoch 1 had no unused credit");
        assertEq(address(bonds).balance, 300 ether, "B's 300 is still in CreditBonds");

        payerB.use(bonds);
        assertEq(bonds.userCredit(2, address(payerB)), 0, "B spent the 300");
        assertEq(address(vault).balance, 500 ether, "vault received A's 200 and B's 300");
        assertEq(address(bonds).balance, 0, "nothing stranded");
    }

    /// Bonding, partial spending and clearing the genuinely unused remainder still work.
    function test_patched_unusedBondStillCleared() public {
        VaultSink vault = new VaultSink();
        CreditBonds bonds = new CreditBonds(address(vault));
        address a = address(0xA11CE);
        address b = address(0xB0B);
        vm.deal(a, 200 ether);
        vm.deal(b, 100 ether);

        vm.prank(a);
        bonds.bond{value: 200 ether}();
        vm.prank(b);
        bonds.bond{value: 100 ether}();
        assertEq(bonds.totalCreditPerEpoch(1), 300 ether, "epoch-1 total");

        bonds.rollEpoch();
        vm.prank(a);
        bonds.sendToVault(a, 150 ether);
        assertEq(bonds.userCredit(1, a), 50 ether, "A has 50 left");
        assertEq(bonds.totalCreditPerEpoch(1), 150 ether, "total drops by the 150 spent");
        assertEq(address(vault).balance, 150 ether, "vault paid");

        bonds.rollEpoch();
        uint256 before = address(this).balance;
        bonds.clearUnusedBond(1);
        assertEq(address(this).balance - before, 150 ether, "clear pays A's unused 50 + B's unused 100");
        assertEq(address(bonds).balance, 0, "contract fully settled");
        assertTrue(bonds.epochCleared(1), "epoch cleared");
        vm.expectRevert(bytes("cleared"));
        bonds.clearUnusedBond(1);
    }
}
