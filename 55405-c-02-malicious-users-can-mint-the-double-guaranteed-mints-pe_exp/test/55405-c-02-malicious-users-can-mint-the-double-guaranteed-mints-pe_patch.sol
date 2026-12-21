// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HeroERC721A._ogMint
// ORs the free-mint flag into the full aux word, as Pashov C-02 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/55405-c-02-malicious-users-can-mint-the-double-guaranteed-mints-pe.sol";

// Patch verification for finding 55405 (OG free mint wipes the paid-mint counter).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55405-c-02-malicious-users-can-mint-the-double-guaranteed-mints-pe_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55405PatchTest is Test {
    uint64 internal constant RINGS = 5;
    uint64 internal constant CAP = 10;

    /// Same attack, patched HeroERC721A: the free mint keeps the paid count, so the
    /// second guaranteed batch reverts with CapReached and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HeroERC721A hero = e.hero();

        vm.expectRevert(HeroERC721A.CapReached.selector);
        e.run();

        // run() reverted, so the first two mints inside it were rolled back too.
        assertEq(hero.paidMinted(), 0, "run rolled back");
        assertEq(hero.balanceOf(address(e)), 0, "no heroes from the attack");
        assertEq(hero.totalSupply(), 0, "supply unchanged");
        console2.log("patched paidMinted after reverted run");
        console2.log(hero.paidMinted());
        console2.log("patched balance after reverted run");
        console2.log(hero.balanceOf(address(e)));
    }

    /// Honest OG flow still works: paid mint up to the cap, free mint, then a
    /// second paid batch is refused and the paid count stays at the cap.
    function test_patched_paidThenFreeKeepsTheCap() public {
        HeroERC721A hero = new HeroERC721A(address(this), RINGS);

        hero.ogMint(address(this), false, CAP, RINGS);
        assertEq(hero.paidMinted(), CAP, "first batch is the cap");
        assertEq(hero.balanceOf(address(this)), CAP, "10 paid");
        assertEq(uint256(hero.auxOf(address(this))) >> 24, CAP, "paid bits hold 10");

        hero.ogMint(address(this), true, 0, RINGS);
        assertEq(uint256(hero.auxOf(address(this))) >> 24, CAP, "paid bits survive the free mint");
        assertEq(hero.balanceOf(address(this)), CAP + RINGS, "10 paid + 5 free");
        assertEq(hero.paidMinted(), CAP, "free mint does not add to paidMinted");

        vm.expectRevert(HeroERC721A.CapReached.selector);
        hero.ogMint(address(this), false, CAP, RINGS);
        assertEq(hero.paidMinted(), CAP, "paid stops at the cap");
        assertEq(hero.balanceOf(address(this)), CAP + RINGS, "balance stays 15");
        console2.log("honest paidMinted after free mint and refused second batch");
        console2.log(hero.paidMinted());
        console2.log("honest balance");
        console2.log(hero.balanceOf(address(this)));
        console2.log("honest aux paid bits");
        console2.log(uint256(hero.auxOf(address(this))) >> 24);

        vm.expectRevert(HeroERC721A.AlreadyMinted.selector);
        hero.ogMint(address(this), true, 0, RINGS);
    }

    /// The free mint can still be taken first, then the guaranteed batch, which
    /// is the order the OG phase is supposed to allow.
    function test_patched_freeThenPaidStillMints() public {
        HeroERC721A hero = new HeroERC721A(address(this), RINGS);

        hero.ogMint(address(this), true, 0, RINGS);
        assertEq(hero.balanceOf(address(this)), RINGS, "5 free");
        assertEq(uint256(hero.auxOf(address(this))) >> 24, 0, "no paid mints yet");

        hero.ogMint(address(this), false, CAP, RINGS);
        assertEq(hero.paidMinted(), CAP, "paid batch after the free mint");
        assertEq(hero.balanceOf(address(this)), CAP + RINGS, "5 free + 10 paid");
        assertEq(uint256(hero.auxOf(address(this))) >> 24, CAP, "paid bits stored after the free flag");

        vm.expectRevert(HeroERC721A.CapReached.selector);
        hero.ogMint(address(this), false, 1, RINGS);
    }
}
