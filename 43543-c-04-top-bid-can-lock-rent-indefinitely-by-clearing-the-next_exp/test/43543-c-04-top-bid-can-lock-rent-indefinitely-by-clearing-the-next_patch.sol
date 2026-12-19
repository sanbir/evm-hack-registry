// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelNextBid is removed,
// the fix Bunni shipped in biddog commit f779eec. The Exploit sends the same calldata
// as before (it reaches the old selector through IAmAmmV1, because the patched
// contract no longer has it).
import "../patch/src/test/43543-c-04-top-bid-can-lock-rent-indefinitely-by-clearing-the-next.sol";

// Patch verification for finding 43543 (top bid can lock rent by clearing the next bid).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43543-c-04-top-bid-can-lock-rent-indefinitely-by-clearing-the-next_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43543PatchTest is Test {
    address constant OUTBIDDER = 0x2222222222222222222222222222222222222222;
    address constant CHALLENGER = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched AmAmm: cancelNextBid hits no function and reverts, so the
    /// bid that displaced the outbidder is rolled back and the fee pot is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AmAmm amAmm = e.amAmm();
        Token bidToken = e.bidToken();
        Token feeToken = e.feeToken();

        assertEq(amAmm.getTopManager(), address(e), "setup: manager is top");
        assertEq(amAmm.getNextManager(), OUTBIDDER, "setup: outbidder is next");
        assertEq(feeToken.balanceOf(address(amAmm)), 1000 ether, "setup: fee pot");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(amAmm.getTopManager(), address(e), "top seat unchanged");
        assertEq(amAmm.getNextManager(), OUTBIDDER, "outbidder still next");
        assertEq(feeToken.balanceOf(address(amAmm)), 1000 ether, "fee pot intact");
        assertEq(feeToken.balanceOf(address(e)), 0, "manager harvested nothing");
        assertEq(bidToken.balanceOf(OUTBIDDER), 0, "outbidder refund rolled back");
        assertEq(e.harvested(), 0, "harvested stays 0");
    }

    /// Honest users can still outbid the next manager, and after K epochs poke
    /// promotes that bidder so harvest pays them the fees. The old cancel selector
    /// no longer clears a waiting bid.
    function test_patched_bidPokeAndHarvestStillWork() public {
        Token bidToken = new Token("BID");
        Token feeToken = new Token("FEE");
        AmAmm amAmm = new AmAmm(bidToken, feeToken, address(this), OUTBIDDER, 100, false);
        feeToken.mint(address(amAmm), 1000 ether);

        uint256 challengerDeposit = 24 * 2 ether;
        bidToken.mint(CHALLENGER, challengerDeposit);
        vm.startPrank(CHALLENGER);
        bidToken.approve(address(amAmm), challengerDeposit);
        amAmm.bid(2 ether, challengerDeposit);
        vm.stopPrank();

        assertEq(amAmm.getNextManager(), CHALLENGER, "challenger is next");
        assertEq(bidToken.balanceOf(OUTBIDDER), 24 ether, "previous next bidder refunded");
        assertEq(amAmm.getTopManager(), address(this), "top seat unchanged before K");

        (bool ok,) = address(amAmm).call(abi.encodeWithSignature("cancelNextBid(address)", CHALLENGER));
        assertFalse(ok, "old cancelNextBid selector is gone");
        assertEq(amAmm.getNextManager(), CHALLENGER, "waiting bid still in place");

        AmAmm ready = new AmAmm(bidToken, feeToken, address(this), OUTBIDDER, 100, true);
        feeToken.mint(address(ready), 1000 ether);
        ready.poke();
        assertEq(ready.getTopManager(), OUTBIDDER, "promoted after K epochs");
        ready.harvest();
        assertEq(feeToken.balanceOf(OUTBIDDER), 1000 ether, "fees paid to new top");
        assertEq(feeToken.balanceOf(address(this)), 0, "former manager got no fees");
    }
}
