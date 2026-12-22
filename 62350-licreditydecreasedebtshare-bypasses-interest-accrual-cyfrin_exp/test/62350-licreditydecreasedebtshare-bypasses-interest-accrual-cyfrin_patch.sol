// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Licredity.decreaseDebtShare()
// calls _collectInterest() before it reads totalDebtShare/totalDebtBalance, the fix
// Licredity shipped in licredity-v1-core PR#59 (commit 8ca2a35). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    Licredity
} from "../patch/src/test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin.sol";

// Patch verification for finding 62350 (decreaseDebtShare bypasses interest accrual).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62350-licreditydecreasedebtshare-bypasses-interest-accrual-cyfrin_exp.sol.
//
// Run offline: forge test --offline -vv
contract DecreaseDebtSharePatchTest is Test {
    uint256 constant DELTA = 1e8 * 1e6;

    /// Same attack, patched Licredity: the direct repay now accrues first, so the share
    /// costs 1.1e14 instead of the 1e14 principal. The borrower holds only the principal,
    /// the burn underflows and the whole interest-free repayment is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Licredity lic = exploit.lic();

        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", uint256(0x11)));
        exploit.run();

        // Nothing was repaid at the stale ratio.
        assertEq(exploit.amountRepaid(), 0, "no interest-free repayment");
        assertEq(exploit.interestSkipped(), 0, "no interest skipped");
        assertEq(lic.totalDebtShare(), 0, "attack rolled back");

        // The same steps outside the exploit: borrow, then repay directly without unlock.
        uint256 id = lic.open();
        uint256 borrowed = lic.increaseDebtShare(id, DELTA, address(this));
        assertEq(borrowed, DELTA, "principal");
        uint256 due = lic.previewRepayWithAccrual(DELTA);
        assertEq(due, 110e12, "accrued debt");

        // Paying back only the principal is no longer possible.
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", uint256(0x11)));
        lic.decreaseDebtShare(id, DELTA, false);
        assertEq(lic.debtShareOf(id), DELTA, "debt still outstanding");
        assertEq(lic.balanceOf(address(this)), borrowed, "principal not burned");
    }

    /// A direct decreaseDebtShare (no unlock) repays in full at the accrued ratio.
    function test_patched_directRepayChargesInterest() public {
        Licredity lic = new Licredity();
        uint256 id = lic.open();
        uint256 borrowed = lic.increaseDebtShare(id, DELTA, address(this));

        // Get the extra debt fungible needed for the interest from a second position.
        uint256 id2 = lic.open();
        lic.increaseDebtShare(id2, lic.previewRepayWithAccrual(DELTA) - borrowed, address(this));
        uint256 due = lic.previewRepayWithAccrual(DELTA);
        uint256 balanceBefore = lic.balanceOf(address(this));

        uint256 repaid = lic.decreaseDebtShare(id, DELTA, false);

        assertTrue(lic.interestAccrued(), "repay accrued interest");
        assertEq(repaid, due, "repaid matches accrued preview");
        assertGt(repaid, borrowed, "interest charged");
        assertEq(repaid, 110e12, "principal + 10%");
        assertEq(lic.balanceOf(address(this)), balanceBefore - repaid, "burned what was owed");
        assertEq(lic.debtShareOf(id), 0, "position repaid");
        assertEq(lic.totalDebtShare(), lic.debtShareOf(id2), "only position 2 remains");
    }

    /// Repaying after unlock works as before: interest is accrued once, not twice.
    function test_patched_unlockThenRepayAccruesOnce() public {
        Licredity lic = new Licredity();
        uint256 id = lic.open();
        uint256 borrowed = lic.increaseDebtShare(id, DELTA, address(this));

        lic.unlock();
        uint256 due = lic.previewRepayWithAccrual(DELTA);
        uint256 id2 = lic.open();
        lic.increaseDebtShare(id2, due - borrowed, address(this));

        uint256 repaid = lic.decreaseDebtShare(id, DELTA, false);
        assertEq(repaid, due, "repaid matches accrued preview");
        assertEq(repaid, 110e12, "principal + 10%, no double accrual");
    }

    /// A partial repay with useBalance (the position owner's in-contract balance) still works.
    function test_patched_partialRepayFromBalance() public {
        Licredity lic = new Licredity();
        uint256 id = lic.open();
        lic.increaseDebtShare(id, DELTA, address(lic));

        uint256 half = DELTA / 2;
        uint256 due = lic.previewRepayWithAccrual(half);
        uint256 repaid = lic.decreaseDebtShare(id, half, true);

        assertEq(repaid, due, "half repaid at the accrued ratio");
        assertEq(repaid, 55e12, "half of 1.1e14");
        assertEq(lic.debtShareOf(id), DELTA - half, "half the shares remain");
        assertEq(lic.totalDebtBalance(), 110e12 - repaid, "balance reduced by the payment");
    }
}
