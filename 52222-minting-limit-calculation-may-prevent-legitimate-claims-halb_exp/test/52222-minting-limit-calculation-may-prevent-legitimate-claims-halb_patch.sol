// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mint() caps
// minterRoleMintedAmount against MINT_LIMIT, as Pepper shipped on the live
// token. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.sol";

// Patch verification for finding 52222 (mint limit keyed off totalSupply).
// The control (the airdrop reverts on the original code) is the PoC's own test,
// test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb_exp.sol.
//
// Run offline: forge test --offline -vv
contract PepperMintLimitPatchTest is Test {
    /// Same run, patched Pepper: claims still fill MINT_LIMIT, but mint() now
    /// counts only minter-role volume, so the 500 ether airdrop succeeds and
    /// the exploit's `require(!ok, "mint should have reverted")` fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pepper p = e.pepper();
        Claimant c = e.claimant();

        vm.expectRevert(bytes("mint should have reverted"));
        e.run();

        // run() rolled back: claim and mint never stuck.
        assertEq(p.totalSupply(), 0, "rolled back");
        assertEq(p.balanceOf(address(e)), 0, "no airdrop stuck from reverted run");
        assertEq(p.minterRoleMintedAmount(), 0, "tracker rolled back");

        // Same claim-then-airdrop sequence without the exploit's "must revert" check:
        // the harm (blocked airdrop) does not happen.
        c.doClaim(p);
        assertEq(p.totalSupply(), p.MINT_LIMIT(), "claims filled 40%");
        assertEq(p.minterRoleMintedAmount(), 0, "claims do not count as minter mints");

        uint256 airdrop = e.AIRDROP();
        vm.prank(address(e));
        p.mint(address(e), airdrop);
        assertEq(p.balanceOf(address(e)), 500 ether, "airdrop landed");
        assertEq(p.minterRoleMintedAmount(), 500 ether, "minter volume recorded");
        assertEq(p.totalSupply(), p.MINT_LIMIT() + 500 ether, "supply is claims plus airdrop");
    }

    /// Honest flows still work: a minter can mint under the 40% budget, claims
    /// still mint independently, and mint still reverts once the minter budget
    /// itself is exhausted.
    function test_patched_claimAndMinterMintStayIndependent() public {
        Pepper p = new Pepper();
        address user = makeAddr("user");
        address recipient = makeAddr("recipient");

        p.mint(recipient, 1_000 ether);
        assertEq(p.balanceOf(recipient), 1_000 ether, "minter mint");
        assertEq(p.minterRoleMintedAmount(), 1_000 ether, "tracker");
        assertEq(p.totalSupply(), 1_000 ether, "supply after mint");

        vm.prank(user);
        p.claim();
        assertEq(p.balanceOf(user), p.CLAIM_AMOUNT(), "claim still mints");
        assertEq(p.minterRoleMintedAmount(), 1_000 ether, "claim does not bump tracker");
        assertEq(p.totalSupply(), p.CLAIM_AMOUNT() + 1_000 ether, "supply after claim");

        // Claims already filled MINT_LIMIT; a further minter mint still fits the
        // remaining minter budget (MINT_LIMIT - 1000 ether).
        p.mint(recipient, 500 ether);
        assertEq(p.balanceOf(recipient), 1_500 ether, "airdrop after claims");
        assertEq(p.minterRoleMintedAmount(), 1_500 ether, "tracker after second mint");

        // The 40% cap still binds minter-role volume.
        uint256 remaining = p.MINT_LIMIT() - p.minterRoleMintedAmount();
        vm.expectRevert("Minting exceeds 40% of total supply for the minter role");
        p.mint(recipient, remaining + 1);

        // Non-minter still cannot mint.
        vm.prank(user);
        vm.expectRevert("Must have minter role to mint");
        p.mint(user, 1 ether);
    }
}
