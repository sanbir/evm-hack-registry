// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ArmadaRedemption.circulatingSupply
// subtracts only RevenueLock's locked (unvested) ARM, read from lockedAtWindDown(), instead of
// the lock's whole balance - the RevenueLock half of the fix Armada shipped in commit d188e7b.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl.sol";

// Patch verification for finding 65988 (circulatingSupply drops entitled-but-unreleased ARM).
// The control (early redeemers take Carol's share on the original code) is the PoC's own test,
// test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65988PatchTest is Test {
    /// Same run, patched redemption: the denominator is 3M, not 1.2M, so the exploit's check
    /// that it saw the shrunken denominator fails and the whole run is rolled back. Replaying the
    /// same redemption sequence without that check pays 100,000 / 100,000 / 300,000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token arm = e.arm();
        Token usdc = e.usdc();
        ArmadaRedemption redemption = e.redemption();
        Holder lock = e.revenueLock();
        Carol carol = e.carol();

        assertEq(redemption.circulatingSupply(), 3_000_000 ether, "Carol's entitled 1.8M is counted");

        vm.expectRevert(bytes("denom"));
        e.run();

        // Rolled back: the treasury still holds every USDC, nobody was paid.
        assertEq(usdc.balanceOf(address(redemption)), 500_000e6, "treasury intact");
        assertEq(usdc.balanceOf(address(e)), 0, "early redeemers got nothing");
        assertEq(usdc.balanceOf(address(carol)), 0, "carol not paid yet");

        // The same sequence the exploit runs (Alice, Bob, then Carol's late release and redeem).
        vm.prank(address(e));
        uint256 alice = redemption.redeem(600_000 ether);
        vm.prank(address(e));
        uint256 bob = redemption.redeem(600_000 ether);
        assertEq(usdc.balanceOf(address(redemption)), 300_000e6, "Carol's share is still there");
        lock.push(arm, address(carol), 1_800_000 ether);
        assertEq(redemption.circulatingSupply(), 1_800_000 ether, "release does not shift the denominator");
        bool carolPaid = carol.redeem(redemption, arm, 1_800_000 ether);

        assertEq(alice, 100_000e6, "alice gets her pro-rata 100,000");
        assertEq(bob, 100_000e6, "bob gets his pro-rata 100,000");
        assertTrue(carolPaid, "carol's late redeem succeeds");
        assertEq(usdc.balanceOf(address(carol)), 300_000e6, "carol gets her 300,000");
        assertEq(usdc.balanceOf(address(redemption)), 0, "treasury split fairly");
        emit log_named_uint("alice USDC", alice);
        emit log_named_uint("bob USDC", bob);
        emit log_named_uint("carol USDC", usdc.balanceOf(address(carol)));
    }

    /// The lock's locked (unvested) ARM is still excluded from the denominator, vested ARM is
    /// counted whether or not it was released, and releasing it does not change anyone's payout.
    function test_patched_lockedArmExcludedAndReleaseInvariant() public {
        Token arm = new Token("ARM", 18);
        Token usdc = new Token("USDC", 6);
        Holder lock = new Holder();
        Carol carol = new Carol();
        address treasury = address(uint160(0x7777));
        address crowdfund = address(uint160(0xCF00));
        ArmadaRedemption redemption = new ArmadaRedemption(arm, usdc, treasury, address(lock), crowdfund);

        arm.mint(treasury, 7_800_000 ether);
        arm.mint(address(lock), 1_800_000 ether); // 900k vested to Carol, 900k still locked
        lock.setLocked(900_000 ether);
        arm.mint(crowdfund, 1_200_000 ether);
        arm.mint(address(this), 1_200_000 ether);
        usdc.mint(address(redemption), 500_000e6);
        arm.approve(address(redemption), type(uint256).max);

        // 12M - 7.8M treasury - 0.9M locked - 1.2M crowdfund = 2.1M: Alice + Bob + Carol's vested 0.9M.
        assertEq(redemption.circulatingSupply(), 2_100_000 ether, "only the locked portion is excluded");

        vm.expectRevert(bytes("lock: not deployer"));
        vm.prank(address(0xBAD));
        lock.setLocked(0);

        uint256 alice = redemption.redeem(600_000 ether);
        lock.push(arm, address(carol), 900_000 ether); // Carol releases her vested ARM mid-way
        assertEq(redemption.circulatingSupply(), 1_500_000 ether, "release leaves the denominator unchanged");
        uint256 bob = redemption.redeem(600_000 ether);
        assertTrue(carol.redeem(redemption, arm, 900_000 ether), "carol redeems");

        // 500,000 USDC over 2.1M ARM: 600k -> 142,857.142857; 900k -> 214,285.714285 (rounding dust stays).
        assertEq(alice, 142_857_142857, "alice pro-rata");
        assertEq(bob, 142_857_142857, "bob pro-rata, same as alice");
        assertEq(usdc.balanceOf(address(carol)), 214_285_714286, "carol pro-rata");
        assertLe(usdc.balanceOf(address(redemption)), 1, "at most rounding dust left");
        assertEq(arm.balanceOf(address(lock)), 900_000 ether, "locked ARM stays in the lock");
    }
}
