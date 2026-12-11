// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FluxToken.getClaimableFlux
// drops the redundant "/ veMax" and "* veMax" from the claimableFlux formula, as finding
// 38185 asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the claim it performs.
import "../patch/src/test/38185-precision-loss-causes-minor-loss-of-flux-when-claiming-with.sol";

// Patch verification for finding 38185 (Alchemix FluxToken precision loss on NFT claims).
// The control (the claimant is short-changed on the original code) is the PoC's own test,
// test/38185-precision-loss-causes-minor-loss-of-flux-when-claiming-with_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38185PatchTest is Test {
    uint256 internal constant FULL_FLUX = 30_000_000_000_000_000; // 3e16: round-trip-free amount for 10 ether
    uint256 internal constant BUGGY_FLUX = 29_999_999_991_708_000; // what the vulnerable formula mints

    /// Same claim, patched FluxToken: the claimant is credited the full amount, so the
    /// Exploit's check that it was short-changed fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluxToken flux = e.flux();

        vm.expectRevert(bytes("harm not demonstrated: dust loss must occur"));
        e.run();

        // The run was rolled back: nothing claimed, nothing credited.
        assertEq(flux.balanceOf(address(e)), 0, "rolled back");
        assertFalse(flux.claimed(e.TOKEN_ID()), "claim rolled back");

        // The same claim, made directly by the NFT owner, now credits the full amount.
        uint256 tokenId = e.TOKEN_ID();
        vm.prank(address(e));
        flux.nftClaim(tokenId);
        uint256 got = flux.balanceOf(address(e));
        assertEq(got, FULL_FLUX, "claimant receives the round-trip-free amount");
        assertEq(got - BUGGY_FLUX, 8_292_000, "the 8,292,000 wei of dust is no longer lost");
        console2.log("patched claim (wei)");
        console2.log(got);
    }

    /// The patched formula is the round-trip-free formula for any amount, still equals the
    /// vulnerable result when there is no remainder, and the claim flow still works.
    function test_patched_claimableFluxAndClaimStillWork() public {
        MockVeALCX ve = new MockVeALCX();
        PatronNFT nft = new PatronNFT();
        FluxToken flux = new FluxToken(address(ve), address(nft));

        uint256[4] memory amounts = [uint256(10 ether), 1 ether, 123_456_789_012_345_678, 7];
        for (uint256 i = 0; i < amounts.length; i++) {
            uint256 bpt = flux.calculateBPT(amounts[i]);
            assertEq(
                flux.getClaimableFlux(amounts[i]),
                (bpt * 2 * (5000 + 10_000)) / 10_000 / 4,
                "matches the round-trip-free formula"
            );
        }

        // No remainder case: (bpt * veMul) is an exact multiple of veMax, so the vulnerable
        // formula gave the same result; the patch does not change it.
        uint256 exactAmount = 365 days * 1000 * 10_000 / 40; // bpt = 365 days * 1000
        uint256 b = flux.calculateBPT(exactAmount);
        assertEq(b, 365 days * 1000, "bpt");
        uint256 vulnerable = (((b * 2) / 365 days) * 365 days * (5000 + 10_000)) / 10_000 / 4;
        assertEq(flux.getClaimableFlux(exactAmount), vulnerable, "unchanged when nothing was truncated");

        // Honest claim: the owner is credited, a second claim and a non-owner claim revert.
        address alice = address(0xA11CE);
        nft.mint(alice, 7, 10 ether);
        vm.prank(alice);
        flux.nftClaim(7);
        assertEq(flux.balanceOf(alice), FULL_FLUX, "alice credited in full");
        assertTrue(flux.claimed(7), "marked claimed");

        vm.prank(alice);
        vm.expectRevert(bytes("already claimed"));
        flux.nftClaim(7);

        nft.mint(alice, 8, 1 ether);
        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("not owner of Patron NFT"));
        flux.nftClaim(8);
    }
}
