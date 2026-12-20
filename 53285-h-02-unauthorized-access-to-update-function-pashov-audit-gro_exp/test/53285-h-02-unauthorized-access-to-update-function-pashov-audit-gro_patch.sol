// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// GigaNameNFTBeforeUpdateHandler.update() requires msg.sender to be the bound
// NameNFT, as the deployed Gigaverse handler requires registeredSystem == msg.sender.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/53285-h-02-unauthorized-access-to-update-function-pashov-audit-gro.sol";

// Patch verification for finding 53285 (unauthorized GigaNameNFTBeforeUpdateHandler.update).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53285-h-02-unauthorized-access-to-update-function-pashov-audit-gro_exp.sol.
//
// Run offline: cd 53285-h-02-unauthorized-access-to-update-function-pashov-audit-gro_exp && forge test --offline -vv
contract Finding53285PatchTest is Test {
    address internal constant STRANGER = address(0xA11CE);

    /// Same Exploit, patched handler: the unauthorized update() reverts, so the
    /// 100 ACCT escrow is never moved and withdraw pays the attacker nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EscrowToken token = e.token();
        NameNFT nft = e.nft();
        AccountSystem account = e.account();
        GigaNameNFTBeforeUpdateHandler handler = e.handler();

        vm.expectRevert(bytes("Incorrect token contract"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker withdrew nothing");
        assertEq(e.taken(), 0, "taken stays 0");

        // Replay the same unauthorized call after an explicit seed so the victim's
        // row is observable: the 100 ACCT and username id 7 stay put.
        address victim = e.VICTIM();
        uint256 tokenId = e.TOKEN_ID();
        uint256 n = e.N();
        nft.mint(victim, tokenId);
        token.mint(address(this), n);
        token.approve(address(account), n);
        account.seed(victim, tokenId, n);

        vm.prank(STRANGER);
        vm.expectRevert(bytes("Incorrect token contract"));
        handler.update(address(nft), STRANGER, tokenId, address(0));

        assertEq(account.escrow(victim), n, "victim keeps 100");
        assertEq(account.usernameId(victim), tokenId, "victim still linked");
        assertEq(account.escrow(STRANGER), 0, "stranger credited nothing");
        assertEq(account.usernameId(STRANGER), 0, "stranger not linked");
        assertEq(token.balanceOf(STRANGER), 0, "stranger holds no ACCT");
    }

    /// The name NFT can still call update(): a transfer-style hook clears the
    /// previous owner's row and credits the recipient, who can withdraw the 100.
    function test_patched_nameNftUpdateStillMovesEscrow() public {
        Exploit e = new Exploit();
        EscrowToken token = e.token();
        NameNFT nft = e.nft();
        AccountSystem account = e.account();
        GigaNameNFTBeforeUpdateHandler handler = e.handler();
        address victim = e.VICTIM();
        uint256 tokenId = e.TOKEN_ID();
        uint256 n = e.N();

        nft.mint(victim, tokenId);
        token.mint(address(this), n);
        token.approve(address(account), n);
        account.seed(victim, tokenId, n);

        vm.prank(address(nft));
        handler.update(address(nft), STRANGER, tokenId, address(0));

        assertEq(account.escrow(victim), 0, "old row cleared");
        assertEq(account.usernameId(victim), 0, "victim unlinked");
        assertEq(account.escrow(STRANGER), n, "recipient credited 100");
        assertEq(account.usernameId(STRANGER), tokenId, "recipient linked");

        vm.prank(STRANGER);
        uint256 withdrawn = account.withdraw();
        assertEq(withdrawn, n, "recipient withdraws 100");
        assertEq(token.balanceOf(STRANGER), n, "100 ACCT paid out");
        assertEq(account.escrow(STRANGER), 0, "escrow emptied");
    }
}
