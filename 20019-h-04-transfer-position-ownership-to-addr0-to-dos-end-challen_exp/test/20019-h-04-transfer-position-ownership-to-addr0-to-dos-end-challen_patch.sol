// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: Position.transferOwnership rejects address(0), the check
// Frankencoin shipped in Ownable.setOwner (commit 4ee5e07). Everything else
// is the vulnerable file, including Exploit.run.
import "../patch/src/test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.sol";

// Patch verification for finding 20019 (transferOwnership(address(0)) DoSes end()).
// The control (the attack locks the bid and the challenger collateral on the
// original code) is the PoC's own test,
// test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Addr0DoSPatchTest is Test {
    /// Same attack, patched Position: transferOwnership(address(0)) reverts, so
    /// run() rolls back and the hub does not keep the bid or the collateral.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        ZCHF zchf = exp.zchf();
        CollateralToken col = exp.col();
        MintingHub hub = exp.hub();
        Position position = exp.position();
        Bidder bidder = exp.bidder();

        assertEq(position.owner(), address(exp), "exploit owns the position");
        assertEq(zchf.balanceOf(address(bidder)), exp.BID(), "bidder funded");
        assertEq(zchf.balanceOf(address(hub)), 0, "hub starts with no bid");
        assertEq(col.balanceOf(address(hub)), 0, "hub starts with no collateral");

        vm.expectRevert(bytes(""));
        exp.run();

        assertEq(position.owner(), address(exp), "owner not zeroed");
        assertEq(zchf.balanceOf(address(bidder)), exp.BID(), "bidder still holds 1060 ZCHF");
        assertEq(zchf.balanceOf(address(hub)), 0, "hub does not keep the bid");
        assertEq(col.balanceOf(address(hub)), 0, "hub does not keep challenger collateral");
        assertFalse(exp.endReverted(), "run rolled back");

        console2.log("owner", position.owner());
        console2.log("bidder ZCHF", zchf.balanceOf(address(bidder)));
        console2.log("hub ZCHF", zchf.balanceOf(address(hub)));
        console2.log("hub collateral", col.balanceOf(address(hub)));
    }

    /// A non-zero transfer still works, and end() still refunds the 7e18 excess
    /// and clears the challenge.
    function test_patched_nonzeroTransferAndEndStillSettle() public {
        ZCHF zchf = new ZCHF();
        CollateralToken col = new CollateralToken();
        MintingHub hub = new MintingHub(zchf);
        Position position = new Position(address(this), address(hub), address(col));
        Bidder bidder = new Bidder(zchf, hub);
        Challenger challenger = new Challenger(col, hub);

        col.mint(address(position), 1e18);
        col.mint(address(challenger), 1e18);
        zchf.mint(address(bidder), 1060e18);

        vm.expectRevert(bytes(""));
        position.transferOwnership(address(0));
        assertEq(position.owner(), address(this), "zero transfer rejected");

        address next = address(0xBEEF);
        position.transferOwnership(next);
        assertEq(position.owner(), next, "nonzero transfer");

        uint256 id = challenger.challenge(position, 1e18);
        bidder.bid(id, 1060e18);

        uint256 nextBefore = zchf.balanceOf(next);
        hub.end(id, false);

        assertEq(zchf.balanceOf(next) - nextBefore, 7e18, "excess refunded to new owner");
        assertEq(hub.challengeBidder(id), address(0), "challenge cleared");
        assertEq(col.balanceOf(address(bidder)), 1e18, "bidder received position collateral");
        assertEq(zchf.balanceOf(address(hub)), 1053e18, "repayment and reward remain");
        assertEq(zchf.balanceOf(address(bidder)), 0, "bid left the bidder");

        console2.log("excess to new owner", zchf.balanceOf(next));
        console2.log("hub ZCHF after end", zchf.balanceOf(address(hub)));
        console2.log("bidder collateral", col.balanceOf(address(bidder)));
    }
}
