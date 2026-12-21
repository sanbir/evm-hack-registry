// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): applyLosses divides
// the second bucket by the stored pre-slash globalReceiptToken and writes that
// total minus the sum of the allocations. Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio.sol";

// Patch verification for finding 55051 (LockingController.applyLosses shrinks the denominator).
// The control (the second bucket is over-slashed on the original code) is the PoC's own test,
// test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55051PatchTest is Test {
    /// Same run, patched controller: bucket 1 is slashed the fair 120, so the exploit's
    /// check for the unfair slash fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LockingController book = e.book();
        Asset asset = e.asset();

        assertEq(book.bucket0(), 600 ether, "bucket 0 starts at 600");
        assertEq(book.bucket1(), 400 ether, "bucket 1 starts at 400");
        assertEq(book.globalReceiptToken(), 1000 ether, "receipts start at 1000");
        assertEq(book.assets(), 1000 ether, "assets start at 1000");
        assertEq(asset.balanceOf(address(book)), 1000 ether, "book holds 1000");
        assertEq(asset.balanceOf(address(this)), 0, "caller starts with nothing");

        vm.expectRevert(bytes("slash is not the unfair amount"));
        e.run();

        assertEq(book.bucket0(), 600 ether, "bucket 0 untouched");
        assertEq(book.bucket1(), 400 ether, "bucket 1 untouched");
        assertEq(book.b1Slash(), 0, "no slash recorded");
        assertEq(book.globalReceiptToken(), 1000 ether, "receipt total untouched");
        assertEq(book.assets(), 1000 ether, "asset accounting untouched");
        assertEq(asset.balanceOf(address(book)), 1000 ether, "book keeps the tokens");
        assertEq(asset.balanceOf(address(this)), 0, "no extra assets paid");
        console2.log("patched run reverted; book still holds");
        console2.log(asset.balanceOf(address(book)));
    }

    /// An honest loss of 300 is split 180 / 120. Bucket 0's claim on the remaining
    /// 700 assets is exactly 420, so redeemExcess pays nothing above that.
    function test_patched_lossIsSplitByTheOriginalTotal() public {
        Asset asset = new Asset();
        LockingController book = new LockingController(asset);

        book.applyLosses(book.LOSS());

        assertEq(book.bucket0(), 420 ether, "bucket 0 left after a 180 slash");
        assertEq(book.bucket1(), 280 ether, "bucket 1 left after a 120 slash");
        assertEq(book.b1Slash(), 120 ether, "bucket 1 slash is the fair 120");
        assertEq(book.bucket0() + book.bucket1(), 700 ether, "slashes sum to the 300 loss");
        assertEq(book.globalReceiptToken(), 700 ether, "receipt total is the pre-slash 1000 minus 300");
        assertEq(book.assets(), 700 ether, "asset accounting falls by the real loss only");
        assertEq(book.globalReceiptToken(), book.bucket0() + book.bucket1(), "receipt total matches the buckets");

        uint256 total = book.bucket0() + book.bucket1();
        uint256 claim = (book.bucket0() * book.assets()) / total;
        assertEq(claim, 420 ether, "bucket 0 claim is the fair 420");

        uint256 extra = book.redeemExcess(address(this));
        assertEq(extra, 0, "nothing above the fair claim");
        assertEq(book.credited(), 0, "credited is 0");
        assertEq(asset.balanceOf(address(this)), 0, "caller received no tokens");
        assertEq(asset.balanceOf(address(book)), 1000 ether, "the surplus transfer moved nothing");

        console2.log("fair bucket0");
        console2.log(book.bucket0());
        console2.log("fair bucket1");
        console2.log(book.bucket1());
        console2.log("fair b1 slash");
        console2.log(book.b1Slash());
        console2.log("extra");
        console2.log(extra);
    }
}
