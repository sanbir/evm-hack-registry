// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FluxToken.calculateBPT
// divides `_amount * bptMultiplier` by BPS, as the Immunefi report recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the claim it performs.
import "../patch/src/test/38191-fluxtokencalculatebpt-uses-wrong-algorithm-causing-fluxtoken.sol";

// Patch verification for finding 38191 (FluxToken.calculateBPT never divides by BPS).
// The control (the 10,000x over-mint happens on the original code) is the PoC's own
// test, test/38191-fluxtokencalculatebpt-uses-wrong-algorithm-causing-fluxtoken_exp.sol.
//
// Run offline: forge test --offline -vv
contract FluxCalculateBPTPatchTest is Test {
    uint256 internal constant TOKEN_DATA = 250_000_000_000_000_000; // the Exploit's NFT
    // getClaimableFlux on the 0.4% bpt of TOKEN_DATA (1e15): the documented amount.
    uint256 internal constant DOCUMENTED_FLUX = 749_999_988_558_000;
    // What the vulnerable code mints for the same NFT (the PoC's profit).
    uint256 internal constant VULNERABLE_FLUX = 7_499_999_999_996_550_000;

    /// Same claim, patched FluxToken: the NFT mints only the documented amount, so the
    /// exploit's check that it got ~10,000x fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluxToken flux = e.flux();

        vm.expectRevert(bytes("harm not demonstrated: inflation should be ~10000x"));
        e.run();

        // The run was rolled back: nothing minted, the NFT is still unclaimed.
        assertEq(flux.balanceOf(address(e)), 0, "no FLUX minted");
        assertFalse(flux.claimed(e.TOKEN_ID()), "claim rolled back");

        // The same claim, made by the NFT owner outside the run's check, mints the
        // documented 0.4% amount, not the 7.5e18 the vulnerable code mints.
        uint256 tokenId = e.TOKEN_ID();
        vm.prank(address(e));
        flux.nftClaim(tokenId);
        uint256 got = flux.balanceOf(address(e));
        assertEq(got, DOCUMENTED_FLUX, "documented 0.4% amount");
        assertEq(VULNERABLE_FLUX / got, 10_000, "vulnerable mint was ~10,000x this");
        emit log_named_uint("patched FLUX minted for the NFT", got);
    }

    /// The patched token still serves NFT holders: calculateBPT returns 0.4% of the
    /// amount, the claim mints the getClaimableFlux amount once, and the claim checks
    /// (owner only, once per NFT) are unchanged.
    function test_patched_nftClaimMintsDocumentedRatio() public {
        MockVeALCX ve = new MockVeALCX();
        PatronNFT nft = new PatronNFT();
        FluxToken flux = new FluxToken(address(ve), address(nft));

        assertEq(flux.calculateBPT(1 ether), 0.004 ether, "0.4% of 1 ether");
        assertEq(flux.calculateBPT(TOKEN_DATA), 1e15, "0.4% of 0.25 ether");

        address holder = address(0xBEEF);
        nft.mint(holder, 7, 1 ether);

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("not owner of Patron NFT"));
        flux.nftClaim(7);

        vm.prank(holder);
        flux.nftClaim(7);
        assertEq(flux.balanceOf(holder), flux.getClaimableFlux(1 ether), "minted the claimable amount");
        assertEq(flux.balanceOf(holder), 2_999_999_989_710_000, "1 ether NFT -> ~3e15 FLUX");

        vm.prank(holder);
        vm.expectRevert(bytes("already claimed"));
        flux.nftClaim(7);
        assertEq(flux.balanceOf(holder), 2_999_999_989_710_000, "no second mint");
    }
}
