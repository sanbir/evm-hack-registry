// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Marketplace.buyAccess pays
// ipToken.getOrCreateRoyaltyVault(recipient) instead of reading royaltyVaults(recipient),
// so a holder who received the NFT by transfer gets a vault on the first payment.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Exploit,
    Erc20,
    IpNFT,
    Marketplace,
    RoyaltyVault
} from "../patch/src/test/62793-transferred-nfts-may-be-missing-royalty-vault-quantstamp-cam.sol";

// Patch verification for finding 62793 (royalty paid to a missing vault after a transfer).
// The control (the royalty is burned on the original code) is the PoC's own test,
// test/62793-transferred-nfts-may-be-missing-royalty-vault-quantstamp-cam_exp.sol.
//
// Run offline: forge test --offline -vv
contract RoyaltyVaultPatchTest is Test {
    uint256 internal constant SHARE = 100 ether;
    address internal constant ALICE = address(0x000000000000000000000000000000000000a11c);
    address internal constant BOB = address(0x0000000000000000000000000000000000000B0b);

    /// Same attack, patched Marketplace: Bob's vault is created during buyAccess and
    /// receives the 100 PAY, so the exploit's own `require(balanceOf(0) == SHARE, "burned")`
    /// fails and nothing reaches address(0).
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Erc20 pay = exp.pay();
        IpNFT nft = exp.nft();

        vm.expectRevert(bytes("burned"));
        exp.run();

        assertEq(pay.balanceOf(address(0)), 0, "nothing burned");
        assertEq(pay.balanceOf(address(exp)), SHARE, "payer keeps the share after the revert");
        assertEq(exp.market().paidTo(), address(0), "no payment recorded");
        assertEq(nft.royaltyVaults(BOB), address(0), "state rolled back");
    }

    /// The same steps, completed by an honest buyer on the patched Marketplace: the new
    /// owner's vault is created and holds the royalty; address(0) receives nothing.
    function test_patched_transferredOwnerIsPaid() public {
        Exploit exp = new Exploit();
        Erc20 pay = exp.pay();
        IpNFT nft = exp.nft();
        Marketplace market = exp.market();

        nft.mint(ALICE);
        nft.transfer(ALICE, BOB);
        assertEq(nft.royaltyVaults(BOB), address(0), "bob starts without a vault");

        pay.mint(address(this), SHARE);
        pay.approve(address(market), SHARE);
        market.buyAccess(address(pay), address(this), BOB, SHARE);

        address vault = nft.royaltyVaults(BOB);
        assertTrue(vault != address(0), "vault created on payment");
        assertEq(RoyaltyVault(vault).owner(), BOB, "vault belongs to the new owner");
        assertEq(market.paidTo(), vault, "paid to bob's vault");
        assertEq(market.lastPaid(), vault, "transfer destination is the vault");
        assertEq(pay.balanceOf(vault), SHARE, "bob's vault holds 100 PAY");
        assertEq(pay.balanceOf(address(0)), 0, "nothing burned");
    }

    /// A minter's existing vault is reused: no second vault, the payment lands in the
    /// vault created at mint.
    function test_patched_existingVaultReused() public {
        Erc20 pay = new Erc20("PAY");
        IpNFT nft = new IpNFT();
        Marketplace market = new Marketplace(nft);

        nft.mint(ALICE);
        address aliceVault = nft.royaltyVaults(ALICE);
        assertTrue(aliceVault != address(0), "mint created alice's vault");

        pay.mint(address(this), 2 * SHARE);
        pay.approve(address(market), 2 * SHARE);
        market.buyAccess(address(pay), address(this), ALICE, SHARE);
        market.buyAccess(address(pay), address(this), ALICE, SHARE);

        assertEq(nft.royaltyVaults(ALICE), aliceVault, "same vault");
        assertEq(market.paidTo(), aliceVault, "paid to the mint-time vault");
        assertEq(pay.balanceOf(aliceVault), 2 * SHARE, "both payments in alice's vault");
        assertEq(pay.balanceOf(address(0)), 0, "nothing burned");
    }
}
