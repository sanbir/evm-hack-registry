// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): JackpotBridgeManager._bridgeFunds
// validates RelayTxData and refuses a relay call whose target is the ticket NFT or USDC, the
// contracts on which the bridge's own address holds custody NFTs and funds.
import "../patch/src/test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.sol";

/// A stand-in bridge endpoint: pulls the approved USDC from the bridge, like a relay depository.
contract MockRelayDepository {
    MockUSDC public immutable usdc;
    mapping(address => uint256) public deposited;

    constructor(MockUSDC _usdc) {
        usdc = _usdc;
    }

    function depositErc20(uint256 amount) external {
        require(usdc.transferFrom(msg.sender, address(this), amount), "pull");
        deposited[msg.sender] += amount;
    }
}

// Patch verification for finding 64140 (Megapot H-01, NFT theft through _bridgeFunds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_exp.sol.
//
// Run offline: cd 64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_exp && forge test --offline -vv
contract MegapotBridgeNftStealPatchTest is Test {
    /// Same attack, patched bridge: the relay call targets the ticket NFT, so _bridgeFunds
    /// reverts before approving or calling anything. The victim's ticket stays in custody.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        JackpotTicketNFT nft = e.nft();
        JackpotBridgeManager bridge = e.bridge();
        MockUSDC usdc = e.usdc();

        vm.expectRevert(JackpotBridgeManager.InvalidBridgeTarget.selector);
        e.run();

        // run() reverted as a whole: nothing was minted, claimed or moved.
        assertEq(nft.ownerOf(e.VICTIM_TICKET()), address(0), "victim ticket never left the (rolled back) custody setup");
        assertEq(e.thief().stolenTokenId(), 0, "thief received no NFT");
        assertEq(usdc.balanceOf(address(e.thief())), 0, "thief got no USDC");
        assertEq(usdc.balanceOf(address(bridge)), 0, "bridge holds no USDC");
    }

    /// The same malicious claim with custody already in place: the victim's ticket stays with
    /// the bridge and the victim's claimable winnings are untouched.
    function test_patched_custodyNftStaysWithBridge() public {
        Exploit e = new Exploit();
        JackpotTicketNFT nft = e.nft();
        JackpotBridgeManager bridge = e.bridge();
        MockUSDC usdc = e.usdc();
        Thief thief = e.thief();
        address attacker = address(0xA11CE);

        nft.mint(address(bridge), e.ATTACKER_TICKET());
        nft.mint(address(bridge), e.VICTIM_TICKET());
        bridge.seedCustody(attacker, e.ATTACKER_TICKET(), e.WINNINGS());
        bridge.seedCustody(e.VICTIM(), e.VICTIM_TICKET(), e.WINNINGS());

        uint256[] memory ids = new uint256[](1);
        ids[0] = e.ATTACKER_TICKET();

        // Target the NFT (the PoC's payload) and, as a variant, USDC itself.
        bytes memory stealNft = abi.encodeWithSignature(
            "safeTransferFrom(address,address,uint256,bytes)", address(bridge), address(thief), e.VICTIM_TICKET(), ""
        );
        JackpotBridgeManager.RelayTxData memory viaNft =
            JackpotBridgeManager.RelayTxData({approveTo: address(thief), to: address(nft), data: stealNft});
        vm.prank(attacker);
        vm.expectRevert(JackpotBridgeManager.InvalidBridgeTarget.selector);
        bridge.claimWinnings(ids, viaNft);

        JackpotBridgeManager.RelayTxData memory viaUsdc = JackpotBridgeManager.RelayTxData({
            approveTo: address(0),
            to: address(usdc),
            data: abi.encodeCall(MockUSDC.transfer, (address(thief), e.WINNINGS()))
        });
        vm.prank(attacker);
        vm.expectRevert(JackpotBridgeManager.InvalidBridgeTarget.selector);
        bridge.claimWinnings(ids, viaUsdc);

        assertEq(nft.ownerOf(e.VICTIM_TICKET()), address(bridge), "victim ticket still in bridge custody");
        assertEq(bridge.ticketOwner(e.VICTIM_TICKET()), e.VICTIM(), "victim still recorded as owner");
        assertEq(bridge.ticketWinnings(e.VICTIM_TICKET()), e.WINNINGS(), "victim winnings untouched");
        assertEq(bridge.ticketWinnings(e.ATTACKER_TICKET()), e.WINNINGS(), "attacker claim rolled back");
        assertEq(usdc.balanceOf(address(thief)), 0, "thief got nothing");
    }

    /// Honest use still works: a winner claims and the bridge pays a real bridge endpoint,
    /// which pulls exactly the claimed USDC; custody of other tickets is unaffected.
    function test_patched_honestClaimBridgesFunds() public {
        MockUSDC usdc = new MockUSDC();
        JackpotTicketNFT nft = new JackpotTicketNFT();
        JackpotBridgeManager bridge = new JackpotBridgeManager(usdc, nft);
        MockRelayDepository relay = new MockRelayDepository(usdc);
        address winner = address(0xCAFE);
        address other = address(0xB0B);

        nft.mint(address(bridge), 7);
        nft.mint(address(bridge), 8);
        bridge.seedCustody(winner, 7, 250e6);
        bridge.seedCustody(other, 8, 100e6);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 7;
        JackpotBridgeManager.RelayTxData memory relayTx = JackpotBridgeManager.RelayTxData({
            approveTo: address(relay),
            to: address(relay),
            data: abi.encodeCall(MockRelayDepository.depositErc20, (250e6))
        });

        vm.prank(winner);
        bridge.claimWinnings(ids, relayTx);

        assertEq(usdc.balanceOf(address(relay)), 250e6, "relay received the winnings");
        assertEq(relay.deposited(address(bridge)), 250e6, "deposit recorded for the bridge");
        assertEq(usdc.balanceOf(address(bridge)), 0, "bridge keeps nothing");
        assertEq(bridge.ticketWinnings(7), 0, "winnings claimed");
        assertEq(nft.ownerOf(8), address(bridge), "other user's ticket still in custody");
        assertEq(bridge.ticketWinnings(8), 100e6, "other user's winnings untouched");
    }
}
