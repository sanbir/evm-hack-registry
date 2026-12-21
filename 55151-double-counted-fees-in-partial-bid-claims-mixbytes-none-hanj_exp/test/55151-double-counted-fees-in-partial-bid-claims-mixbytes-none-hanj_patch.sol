// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: _claimOrder subtracts the unfilled fee from lobReservesByTokenId
// when that fee is transferred back. ProxyLOBFixed and Exploit are unchanged.
import "../patch/src/test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj.sol";

// The control on the original code is test_exploit_unfilled_fee_taken_from_other_lp
// in test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract Finding55151PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Quote quote = e.quote();
        ProxyLOB lob = e.lob();
        uint256 callerBefore = quote.balanceOf(address(this));
        uint256 bookBefore = quote.balanceOf(address(lob));
        uint256 reservesBefore = lob.lobReservesByTokenId();

        vm.expectRevert(bytes("phantom"));
        e.run();

        assertEq(quote.balanceOf(address(this)), callerBefore, "caller gained nothing");
        assertEq(quote.balanceOf(address(lob)), bookBefore, "book unchanged");
        assertEq(lob.lobReservesByTokenId(), reservesBefore, "reserves unchanged");
        assertEq(e.stolen(), 0, "no phantom left recorded");
        console2.log("caller", quote.balanceOf(address(this)));
        console2.log("book", quote.balanceOf(address(lob)));
        console2.log("reserves", lob.lobReservesByTokenId());
    }

    /// A 1,000-share bid, 400 filled, rest cancelled. The 60 unfilled fee comes
    /// back, reserves end at 0, and the other LP's 60 stays in the book.
    function test_patched_partialClaimLeavesOtherLp() public {
        Quote quote = new Quote();
        ProxyLOB lob = new ProxyLOB(quote);
        quote.mint(address(lob), 60 ether);
        quote.mint(address(this), 1_100 ether);
        quote.approve(address(lob), 1_100 ether);

        lob.placeBid(1_000, 1 ether, 0.1 ether);
        assertEq(lob.lobReservesByTokenId(), 1_100 ether, "locked 1000 principal and 100 fee");
        assertEq(quote.balanceOf(address(lob)), 1_160 ether, "book holds the bid plus 60");

        lob.claimOrder(400, 1_000, 1 ether, false);

        assertEq(lob.passiveFeeRemoved(), 40 ether, "filled fee stays 40");
        assertEq(lob.feeReturned(), 60 ether, "unfilled fee returned");
        assertEq(lob.lobReservesByTokenId(), 0, "returned fee left reserves");
        assertEq(lob.phantom(), 0, "no reserve left on the bid");
        assertEq(quote.balanceOf(address(uint160(1))), 400 ether, "filled principal paid");
        assertEq(quote.balanceOf(address(uint160(2))), 40 ether, "filled fee paid");
        assertEq(quote.balanceOf(address(this)), 660 ether, "600 principal and 60 fee back");
        assertEq(quote.balanceOf(address(lob)), 60 ether, "other lp keeps 60");

        lob.withdrawReserves(address(this));
        assertEq(quote.balanceOf(address(this)), 660 ether, "withdraw sends nothing more");
        assertEq(quote.balanceOf(address(lob)), 60 ether, "other lp still has 60");
        assertEq(lob.lobReservesByTokenId(), 0, "reserves stay 0");

        console2.log("reserves", lob.lobReservesByTokenId());
        console2.log("returnedToCaller", quote.balanceOf(address(this)));
        console2.log("otherLp", quote.balanceOf(address(lob)));
        console2.log("filledFee", quote.balanceOf(address(uint160(2))));
    }
}
