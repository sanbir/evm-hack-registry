// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy of the PoC contracts (patch/fix.diff). tryAvertChallenge and
// notifyChallengeSucceeded follow Frankencoin commit 856c7a9: an absurd price
// no longer overflows those two multiplications. The Exploit is unchanged.
import "../patch/src/test/20020-h-05-position-owners-can-deny-liquidations-code4rena-franken.sol";

// Patch verification for finding 20020 (position owners deny liquidations).
// The control (the attack locks the escrow on the original code) is the PoC's
// own test, test/20020-h-05-position-owners-can-deny-liquidations-code4rena-franken_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract DenyLiquidationsPatchTest is Test {
    /// Same attack, patched Position: end() settles, so the exploit's own
    /// require(endReverted) fails and the challenger's collateral is not locked.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        CollateralToken token = exp.token();
        MintingHub hub = exp.hub();
        Challenger challenger = exp.challenger();

        assertEq(token.balanceOf(address(challenger)), exp.LOCKED_TOTAL(), "challenger funded");
        assertEq(token.balanceOf(address(hub)), 0, "hub empty pre-attack");

        vm.expectRevert(bytes("end() should have reverted"));
        exp.run();

        assertEq(token.balanceOf(address(challenger)), exp.LOCKED_TOTAL(), "challenger keeps 2e18");
        assertEq(token.balanceOf(address(hub)), 0, "hub does not keep a locked escrow");
        assertFalse(exp.endReverted(), "reverted run did not record a settlement failure");
        assertFalse(exp.bidReverted(), "reverted run did not record a bid failure");
    }

    /// A sane price still settles through end(), and a bid at the liquidation
    /// price still averts. A bid one unit below does not.
    function test_patched_sanePriceSettlesAndBidAverts() public {
        CollateralToken token = new CollateralToken();
        MintingHub hub = new MintingHub();
        Position posEnd = new Position(address(this), address(hub), address(token), 0, 1e18);
        Position posBid = new Position(address(this), address(hub), address(token), 1000, 1e18);
        Challenger challenger = new Challenger(token, hub);

        posEnd.adjustPrice(2e18);
        assertEq(posEnd.price(), 2e18, "owner can still raise a sane price");

        token.mint(address(posEnd), 1e18);
        token.mint(address(posBid), 1e18);
        token.mint(address(challenger), 2e18);

        uint256 idEnd = challenger.challenge(posEnd, 1e18);
        uint256 idBid = challenger.challenge(posBid, 1e18);
        assertEq(token.balanceOf(address(hub)), 2e18, "both challenges escrowed");

        hub.end(idEnd);
        assertEq(token.balanceOf(address(challenger)), 1e18, "end returned 1e18");
        assertEq(token.balanceOf(address(hub)), 1e18, "open challenge still escrowed");
        assertEq(posEnd.challengedAmount(), 0, "settled challenge cleared");
        assertEq(posEnd.minted(), 0, "no mint to repay");

        // price 1e18, size 1e18 => bid must be >= 1e18.
        hub.bid(idBid, 1e18 - 1, 1e18);
        assertEq(posBid.challengedAmount(), 1e18, "low bid does not avert");

        hub.bid(idBid, 1e18, 1e18);
        assertEq(posBid.challengedAmount(), 0, "bid at the liquidation price averts");
        assertEq(token.balanceOf(address(this)), 1e18, "bidder received the position collateral");
    }

    /// The denial itself: price = type(uint256).max no longer bricks end() or bid().
    /// Both escrows come back to the challenger.
    function test_patched_maxPriceChallengeSettles() public {
        CollateralToken token = new CollateralToken();
        MintingHub hub = new MintingHub();
        Position posEnd = new Position(address(this), address(hub), address(token), 0, 1e18);
        Position posBid = new Position(address(this), address(hub), address(token), 1000, 1e18);
        Challenger challenger = new Challenger(token, hub);

        posEnd.adjustPrice(type(uint256).max);
        posBid.adjustPrice(type(uint256).max);
        token.mint(address(posEnd), 1e18);
        token.mint(address(posBid), 1e18);
        token.mint(address(challenger), 2e18);

        uint256 idEnd = challenger.challenge(posEnd, 1e18);
        uint256 idBid = challenger.challenge(posBid, 1e18);
        assertEq(token.balanceOf(address(hub)), 2e18, "escrowed against both positions");

        hub.end(idEnd);
        assertEq(token.balanceOf(address(challenger)), 1e18, "max-price end returned 1e18");
        assertEq(token.balanceOf(address(hub)), 1e18, "open challenge still held");
        assertEq(posEnd.minted(), 0, "repayment stayed at minted");

        hub.bid(idBid, 10_000 ether, 1e18);
        assertEq(posBid.challengedAmount(), 1e18, "overflowing price is not averted");
        (,,,, address bidder, uint256 bidAmt) = hub.challenges(idBid);
        assertEq(bidder, address(this), "bid was recorded");
        assertEq(bidAmt, 10_000 ether, "bid amount stored");

        vm.warp(block.timestamp + 1000);
        hub.end(idBid);
        assertEq(token.balanceOf(address(hub)), 0, "second escrow released");
        assertEq(token.balanceOf(address(challenger)), 2e18, "challenger made whole");
    }
}
