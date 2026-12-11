// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gauge.notifyUnsubscribeWithContext
// pays the rewards to subscriber[posKey], the LP recorded when the position was subscribed,
// instead of ownerAddr (the NFT owner the position manager reads after transferFrom has
// already written the buyer). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.sol";

// Patch verification for finding 62813 (BMX Deli Swap H-6: an LP NFT transfer pays the
// position's accrued rewards to the buyer). The control (the buyer is paid on the original
// code) is the PoC's own test,
// test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62813PatchTest is Test {
    uint256 internal constant N = 1_000 ether;
    bytes32 internal constant POS = bytes32(uint256(1));

    /// Same run, patched gauge: the transfer pays the 1,000 BMX to the old LP, so the
    /// exploit's check that the old LP was left with nothing fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token bmx = e.bmx();
        Gauge gauge = e.gauge();
        PositionManager pm = e.pm();
        Lp lp = e.lp();

        vm.expectRevert(bytes("old LP still holds rewards"));
        e.run();

        // The run was rolled back: the buyer got nothing and holds no NFT.
        assertEq(bmx.balanceOf(address(e)), 0, "buyer was not paid");
        assertEq(bmx.balanceOf(address(lp)), 0, "rolled back");
        assertEq(pm.ownerOf(1), address(0), "no NFT minted");

        // Replay the same steps outside the exploit's assertions: the sale moves the NFT
        // to the buyer and the 1,000 BMX to the LP who accrued it.
        address buyer = address(e);
        bmx.mint(address(gauge), N);
        pm.mint(address(lp), 1);
        lp.open(pm, 1, N);
        assertEq(gauge.subscriber(POS), address(lp), "LP recorded at subscribe");
        lp.sell(pm, buyer, 1);

        assertEq(pm.ownerOf(1), buyer, "buyer holds the NFT");
        assertEq(bmx.balanceOf(address(lp)), N, "old LP is paid its 1000 BMX");
        assertEq(bmx.balanceOf(buyer), 0, "buyer is paid nothing");
        assertEq(bmx.balanceOf(address(gauge)), 0, "gauge paid out exactly N");
        assertEq(gauge.accrued(POS), 0, "accrual settled");
        assertEq(gauge.subscriber(POS), address(0), "subscription cleared");
        console2.log("old LP BMX after sale", bmx.balanceOf(address(lp)));
        console2.log("buyer BMX after sale", bmx.balanceOf(buyer));
    }

    /// The patched gauge still settles every subscription to the LP that held it: the buyer
    /// can subscribe the position it bought and is paid its own rewards when it sells on.
    function test_patched_eachOwnerIsPaidItsOwnRewards() public {
        Token bmx = new Token();
        Gauge gauge = new Gauge(bmx);
        PositionManager pm = new PositionManager(gauge);
        gauge.setManager(address(pm));
        Lp first = new Lp();
        Lp second = new Lp();
        address third = address(0xBEEF);

        bmx.mint(address(gauge), N + 500 ether);
        pm.mint(address(first), 1);

        // First LP accrues 1000 BMX and sells to the second LP.
        first.open(pm, 1, N);
        first.sell(pm, address(second), 1);
        assertEq(bmx.balanceOf(address(first)), N, "first LP paid its 1000");
        assertEq(bmx.balanceOf(address(second)), 0, "second LP not paid for the first's rewards");
        assertEq(pm.ownerOf(1), address(second), "second LP holds the NFT");
        assertFalse(pm.hasSubscriber(1), "unsubscribed on transfer");

        // The second LP subscribes the position it bought, accrues 500 and sells on.
        second.open(pm, 1, 500 ether);
        assertEq(gauge.subscriber(POS), address(second), "second LP recorded");
        second.sell(pm, third, 1);
        assertEq(bmx.balanceOf(address(second)), 500 ether, "second LP paid its own 500");
        assertEq(bmx.balanceOf(third), 0, "third owner paid nothing");
        assertEq(bmx.balanceOf(address(first)), N, "first LP unchanged");
        assertEq(bmx.balanceOf(address(gauge)), 0, "gauge paid out exactly what accrued");
        assertEq(pm.ownerOf(1), third, "third owner holds the NFT");

        // An unsubscribed transfer pays nobody.
        vm.prank(third);
        pm.transferFrom(third, address(0xCAFE), 1);
        assertEq(bmx.balanceOf(address(0xCAFE)), 0, "no subscription, no payout");
    }
}
