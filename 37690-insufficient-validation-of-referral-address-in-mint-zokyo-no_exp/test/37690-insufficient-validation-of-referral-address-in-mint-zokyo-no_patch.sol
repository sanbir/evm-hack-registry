// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Nft.mint pays the
// referral fee only to a nonzero, authorized referrer that is not the caller, as
// Zokyo recommended. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    Exploit,
    Nft
} from "../patch/src/test/37690-insufficient-validation-of-referral-address-in-mint-zokyo-no.sol";

// Patch verification for finding 37690 (unvalidated referral address in mint).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37690-insufficient-validation-of-referral-address-in-mint-zokyo-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37690PatchTest is Test {
    address internal constant REAL = 0x3333333333333333333333333333333333333333;
    address internal constant BUYER = address(0xB0B);

    /// Same attack, patched mint: the self-referral reverts, so the minter keeps no
    /// fee, nothing is minted and no ETH stays in the contract.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 2 ether);
        Exploit e = new Exploit();
        Nft nft = e.nft();

        vm.expectRevert(bytes("referral"));
        e.run{value: 1 ether}();

        assertEq(address(e).balance, 0, "minter kept no referral fee");
        assertEq(address(this).balance, 2 ether, "the 1 ETH came back with the revert");
        assertEq(address(nft).balance, 0, "nothing paid into the contract");
        assertEq(nft.minted(address(e)), 0, "nothing minted");
        assertEq(REAL.balance, 0, "authorized referrer untouched");
    }

    /// An honest buyer naming the authorized referrer still mints, and the referrer
    /// receives the 0.1 ETH fee while the contract keeps 0.9 ETH.
    function test_patched_authorizedReferrerIsPaid() public {
        Nft nft = new Nft(REAL);
        vm.deal(BUYER, 1 ether);

        vm.prank(BUYER);
        nft.mint{value: 1 ether}(REAL);

        assertEq(REAL.balance, 0.1 ether, "authorized referrer received 0.1 ETH");
        assertEq(address(nft).balance, 0.9 ether, "contract kept 0.9 ETH");
        assertEq(nft.minted(BUYER), 1, "one NFT minted");
    }

    /// address(0), the caller and any unregistered address are refused as referrals.
    function test_patched_rejectsInvalidReferrals() public {
        Nft nft = new Nft(REAL);
        vm.deal(BUYER, 3 ether);

        vm.startPrank(BUYER);
        vm.expectRevert(bytes("referral"));
        nft.mint{value: 1 ether}(address(0));
        vm.expectRevert(bytes("referral"));
        nft.mint{value: 1 ether}(BUYER);
        vm.expectRevert(bytes("referral"));
        nft.mint{value: 1 ether}(address(0xCAFE));
        vm.stopPrank();

        assertEq(BUYER.balance, 3 ether, "buyer kept every ETH");
        assertEq(nft.minted(BUYER), 0, "nothing minted");
    }
}
