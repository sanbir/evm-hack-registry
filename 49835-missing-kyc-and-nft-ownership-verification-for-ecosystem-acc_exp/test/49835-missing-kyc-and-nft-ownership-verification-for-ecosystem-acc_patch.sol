// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MembershipFactory.joinDAO
// first requires OWPIdentity.isKYC(msg.sender) and a non-zero ecosystem NFT balance,
// as the finding recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    ERC20,
    Exploit,
    MembershipFactory,
    OWPIdentity
} from "../patch/src/test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.sol";

// Patch verification for finding 49835 (joinDAO mints with no KYC / ecosystem NFT check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49835PatchTest is Test {
    address constant WALLET = address(0xCAFE);

    /// Same attack, patched factory: the unverified caller's joinDAO reverts with "KYC",
    /// so no membership is minted, no OWP moves and the only tier seat stays free.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MembershipFactory factory = e.factory();
        ERC20 currency = e.currency();

        vm.expectRevert(bytes("KYC"));
        e.run();

        assertEq(e.membership().balanceOf(address(e)), 0, "no membership minted");
        assertEq(factory.tierMinted(), 0, "the only tier seat is still free");
        assertEq(currency.balanceOf(address(e)), 100 ether, "caller keeps its 100 OWP");
        assertEq(currency.balanceOf(WALLET), 0, "no platform fee taken");
        assertEq(currency.balanceOf(address(factory)), 0, "no DAO payment taken");
    }

    /// A KYC-verified ecosystem NFT holder can still join: pays 20 OWP fee + 80 OWP to the
    /// DAO and receives the membership.
    function test_patched_verifiedHolderJoins() public {
        (ERC20 currency, ERC20 membership, ERC20 nft, OWPIdentity identity, MembershipFactory factory) = _deploy();
        address user = makeAddr("verifiedUser");
        identity.setKYC(user, true);
        nft.mint(user, 1);
        currency.mint(user, 100 ether);

        vm.startPrank(user);
        currency.approve(address(factory), 100 ether);
        factory.joinDAO(address(factory), 0);
        vm.stopPrank();

        assertEq(membership.balanceOf(user), 1, "membership minted");
        assertEq(factory.tierMinted(), 1, "seat taken by the verified user");
        assertEq(currency.balanceOf(WALLET), 20 ether, "platform fee");
        assertEq(currency.balanceOf(address(factory)), 80 ether, "DAO payment");
        assertEq(currency.balanceOf(user), 0, "price paid");
    }

    /// Each check is enforced on its own: KYC without the NFT reverts with "ecosystem NFT",
    /// the NFT without KYC reverts with "KYC".
    function test_patched_bothChecksRequired() public {
        (ERC20 currency, ERC20 membership, ERC20 nft, OWPIdentity identity, MembershipFactory factory) = _deploy();
        address kycOnly = makeAddr("kycOnly");
        address nftOnly = makeAddr("nftOnly");
        identity.setKYC(kycOnly, true);
        nft.mint(nftOnly, 1);
        currency.mint(kycOnly, 100 ether);
        currency.mint(nftOnly, 100 ether);

        vm.startPrank(kycOnly);
        currency.approve(address(factory), 100 ether);
        vm.expectRevert(bytes("ecosystem NFT"));
        factory.joinDAO(address(factory), 0);
        vm.stopPrank();

        vm.startPrank(nftOnly);
        currency.approve(address(factory), 100 ether);
        vm.expectRevert(bytes("KYC"));
        factory.joinDAO(address(factory), 0);
        vm.stopPrank();

        assertEq(membership.balanceOf(kycOnly) + membership.balanceOf(nftOnly), 0, "no membership minted");
        assertEq(factory.tierMinted(), 0, "seat still free");
    }

    function _deploy()
        internal
        returns (ERC20 currency, ERC20 membership, ERC20 nft, OWPIdentity identity, MembershipFactory factory)
    {
        currency = new ERC20("OWP", "OWP", 18);
        membership = new ERC20("DAO Membership", "MEMBER", 0);
        nft = new ERC20("Ecosystem NFT", "OWNFT", 0);
        identity = new OWPIdentity();
        factory = new MembershipFactory(membership, currency, nft, identity, WALLET);
    }
}
