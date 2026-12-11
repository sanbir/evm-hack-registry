// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EarningBook.shareCommission
// calls _reCalFs for the sponsor right after crediting it and for the payer at the end.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po.sol";

// Patch verification for finding 40669 (shared earnings leave the pool owner's fs stale).
// The control (the stale fs pays 100 instead of 150 on the original code) is the PoC's own
// test, test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40669PatchTest is Test {
    address internal constant PAYER = address(0xB0B);

    /// Same run, patched book: fs is refreshed to 75 inside shareCommission, so the run's
    /// check that it stayed at the stale 50 reverts and no reward is paid on a stale power.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EarningBook book = e.book();
        Reward reward = e.reward();

        vm.expectRevert(bytes("fs stayed 0.5"));
        e.run();

        // The whole run is rolled back: nothing paid on the stale fs, nothing recorded.
        assertEq(reward.balanceOf(address(e)), 0, "no reward paid on stale fs");
        assertEq(e.staleReward(), 0, "no stale payout recorded");
        assertEq(book.fsOf(address(e)), 0, "state rolled back");

        // The same steps outside the require-chain: fs follows the commission at once.
        book.configure(address(e), 100, 100, 200);
        book.configure(PAYER, 50, 0, 200);
        book.shareCommission(PAYER);
        assertEq(book.balanceOf(address(e)), 150, "owner balance 150");
        assertEq(book.fsOf(address(e)), 75, "fs refreshed to 0.75 by shareCommission");
        console2.log("patched owner fs hundredths", book.fsOf(address(e)));
    }

    /// Honest flow: the owner is credited a commission and is paid on the fresh fs without
    /// anyone calling reCalFs; the payer's fs follows its debit; the public reCalFs still works.
    function test_patched_commissionRefreshesFsAndPaysFairly() public {
        EarningBook book = new EarningBook(address(this));
        book.configure(address(this), 100, 100, 200);
        book.configure(PAYER, 50, 0, 200);
        assertEq(book.fsOf(PAYER), 25, "payer fs 50/200 before");

        book.shareCommission(PAYER);
        assertEq(book.balanceOf(address(this)), 150, "owner credited 50");
        assertEq(book.fsOf(address(this)), 75, "owner fs 150/200");
        assertEq(book.balanceOf(PAYER), 0, "payer debited 50");
        assertEq(book.fsOf(PAYER), 0, "payer fs 0/200");
        assertEq(book.sharedA(PAYER), 0, "payer sharedA synced");

        uint256 paid = book.claim(address(this));
        assertEq(paid, 150, "fair reward without a manual reCalFs");
        assertEq(book.reward().balanceOf(address(this)), 150, "reward minted");

        // A second shareCommission with nothing unshared is a no-op.
        book.shareCommission(PAYER);
        assertEq(book.fsOf(address(this)), 75, "fs unchanged");

        // The public wrapper Goat added still refreshes after a direct change.
        book.configure(address(this), 200, 200, 200);
        book.reCalFs(address(this));
        assertEq(book.fsOf(address(this)), 100, "reCalFs still works");
        console2.log("patched reward", paid);
    }
}
