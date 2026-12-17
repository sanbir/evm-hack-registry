// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): JackpotBridgeManager._bridgeFunds
// ignores RelayTxData.to and .data and deposits the claim through the relay created in the
// constructor. A user-supplied call can no longer move a custody NFT.
import "../patch/src/test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.sol";

/// @notice Would steal ticket 42 if the bridge still called `to` with `data`.
contract NftStealHelper {
    function steal(address nft, address from, address to, uint256 tokenId) external {
        JackpotTicketNFT(nft).safeTransferFrom(from, to, tokenId, "");
    }
}

// Patch verification for finding 64140 (Megapot H-01, NFT theft through _bridgeFunds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_exp.sol.
//
// Run offline: cd 64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_exp && forge test --offline -vv
contract MegapotBridgeNftStealPatchTest is Test {
    /// Same attack, patched bridge: run() still builds the NFT safeTransferFrom payload, the
    /// bridge deposits the claim on its relay instead, and the theft require reverts. A second
    /// claim, with custody already in place, points `to` at a helper that would call
    /// safeTransferFrom(bridge, thief, 42). Ticket 42 stays with the bridge.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("harm: NFT not stolen"));
        e.run();

        JackpotTicketNFT nft = e.nft();
        JackpotBridgeManager bridge = e.bridge();
        MockUSDC usdc = e.usdc();
        Thief thief = e.thief();

        nft.mint(address(bridge), e.ATTACKER_TICKET());
        nft.mint(address(bridge), e.VICTIM_TICKET());
        bridge.seedCustody(e.ATTACKER(), e.ATTACKER_TICKET(), e.WINNINGS());
        bridge.seedCustody(e.VICTIM(), e.VICTIM_TICKET(), e.WINNINGS());

        NftStealHelper helper = new NftStealHelper();
        bytes memory steal = abi.encodeCall(
            NftStealHelper.steal, (address(nft), address(bridge), address(thief), e.VICTIM_TICKET())
        );
        JackpotBridgeManager.RelayTxData memory viaHelper = JackpotBridgeManager.RelayTxData({
            approveTo: address(thief), to: address(helper), data: steal
        });
        uint256[] memory ids = new uint256[](1);
        ids[0] = e.ATTACKER_TICKET();

        vm.prank(e.ATTACKER());
        bridge.claimWinnings(ids, viaHelper);

        assertEq(nft.ownerOf(e.VICTIM_TICKET()), address(bridge), "victim ticket still in bridge custody");
        assertEq(bridge.ticketOwner(e.VICTIM_TICKET()), e.VICTIM(), "victim still recorded as owner");
        assertEq(bridge.ticketWinnings(e.VICTIM_TICKET()), e.WINNINGS(), "victim winnings untouched");
        assertEq(usdc.balanceOf(address(thief)), 0, "thief got no USDC");
        assertEq(thief.stolenTokenId(), 0, "thief received no NFT");
        RelayDepository relay = RelayDepository(bridge.relayDepository());
        assertEq(usdc.balanceOf(address(relay)), e.WINNINGS(), "attacker's own claim went to the relay");
        assertEq(relay.deposited(address(bridge)), e.WINNINGS(), "relay recorded the bridge deposit");
    }

    /// A claim whose `to` is USDC and whose calldata is a transfer to the thief also leaves
    /// ticket 42 in custody. The bridge never makes that call.
    function test_patched_custodyNftStaysWithBridge() public {
        Exploit e = new Exploit();
        JackpotTicketNFT nft = e.nft();
        JackpotBridgeManager bridge = e.bridge();
        MockUSDC usdc = e.usdc();
        Thief thief = e.thief();

        nft.mint(address(bridge), e.ATTACKER_TICKET());
        nft.mint(address(bridge), e.VICTIM_TICKET());
        bridge.seedCustody(e.ATTACKER(), e.ATTACKER_TICKET(), e.WINNINGS());
        bridge.seedCustody(e.VICTIM(), e.VICTIM_TICKET(), e.WINNINGS());

        uint256[] memory ids = new uint256[](1);
        ids[0] = e.ATTACKER_TICKET();
        JackpotBridgeManager.RelayTxData memory viaUsdc = JackpotBridgeManager.RelayTxData({
            approveTo: address(0),
            to: address(usdc),
            data: abi.encodeCall(MockUSDC.transfer, (address(thief), e.WINNINGS()))
        });

        vm.prank(e.ATTACKER());
        bridge.claimWinnings(ids, viaUsdc);

        assertEq(nft.ownerOf(e.VICTIM_TICKET()), address(bridge), "victim ticket still in bridge custody");
        assertEq(bridge.ticketOwner(e.VICTIM_TICKET()), e.VICTIM(), "victim still recorded as owner");
        assertEq(bridge.ticketWinnings(e.VICTIM_TICKET()), e.WINNINGS(), "victim winnings untouched");
        assertEq(bridge.ticketWinnings(e.ATTACKER_TICKET()), 0, "attacker claim was paid");
        assertEq(usdc.balanceOf(address(thief)), 0, "thief got nothing");
        assertEq(usdc.balanceOf(bridge.relayDepository()), e.WINNINGS(), "USDC went to the relay");
    }

    /// Honest use still works: a winner claims and the bridge's own relay pulls exactly the
    /// claimed USDC, even when the supplied calldata is a transfer somewhere else.
    function test_patched_honestClaimBridgesFunds() public {
        MockUSDC usdc = new MockUSDC();
        JackpotTicketNFT nft = new JackpotTicketNFT();
        JackpotBridgeManager bridge = new JackpotBridgeManager(usdc, nft);
        address winner = address(0xCAFE);
        address other = address(0xB0B);

        nft.mint(address(bridge), 7);
        nft.mint(address(bridge), 8);
        bridge.seedCustody(winner, 7, 250e6);
        bridge.seedCustody(other, 8, 100e6);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 7;
        JackpotBridgeManager.RelayTxData memory relayTx = JackpotBridgeManager.RelayTxData({
            approveTo: address(0),
            to: address(usdc),
            data: abi.encodeCall(MockUSDC.transfer, (winner, 250e6))
        });

        vm.prank(winner);
        bridge.claimWinnings(ids, relayTx);

        RelayDepository relay = RelayDepository(bridge.relayDepository());
        assertEq(usdc.balanceOf(address(relay)), 250e6, "relay received the winnings");
        assertEq(relay.deposited(address(bridge)), 250e6, "deposit recorded for the bridge");
        assertEq(usdc.balanceOf(address(bridge)), 0, "bridge keeps nothing");
        assertEq(usdc.balanceOf(winner), 0, "the supplied transfer did not run");
        assertEq(bridge.ticketWinnings(7), 0, "winnings claimed");
        assertEq(nft.ownerOf(8), address(bridge), "other user's ticket still in custody");
        assertEq(bridge.ticketWinnings(8), 100e6, "other user's winnings untouched");
    }
}
