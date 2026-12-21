// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Arkouda.BASE_REWARD is
// 3 ether, the minimum tier Zokyo's recommendation asks for. Everything else is
// byte-for-byte the vulnerable file, including ArkoudaFixed, the Exploit and the
// run it performs.
import "../patch/src/test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none.sol";

// Patch verification for finding 56421 (Arkouda.BASE_REWARD is 10 ARK instead of 3).
// The control (the over-mint happens on the original code) is the PoC's own test,
// test/56421-value-of-base-reward-state-variable-is-incorrect-zokyo-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56421PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    function setUp() public {
        vm.warp(1 + 10 days);
    }

    /// Same run, patched Arkouda: 10 days mint 30 ARK, so the exploit's check that
    /// it got the overstated 100 ARK fails and the 70 ARK excess is never paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("minted"));
        e.run();

        // The run was rolled back: no Arkouda instance, no excess booked, holder unpaid.
        assertEq(address(e.arkouda()), address(0), "deploy rolled back");
        assertEq(e.minted(), 0, "no overstated mint recorded");
        assertEq(e.excess(), 0, "no excess recorded");

        // Replay the same claim path on a fresh patched Arkouda: 10 days pay 30 ARK.
        Arkouda arkouda = new Arkouda();
        arkouda.mintNft(address(this), 1, 1);
        arkouda.claimReward(1);
        assertEq(arkouda.BASE_REWARD(), 3 ether, "constant is 3");
        assertEq(arkouda.lastDays(), 10, "days");
        assertEq(arkouda.lastReward(), 30 ether, "10 days * 3");
        assertEq(arkouda.specReward(), 30 ether, "spec");
        assertEq(arkouda.balanceOf(address(this)), 30 ether, "holder got the spec amount");
        assertEq(arkouda.balanceOf(ATTACKER), 0, "holder was not paid an excess");
        vm.expectRevert(bytes("bal"));
        arkouda.transfer(ATTACKER, 70 ether);
    }

    /// An honest holder can still claim and transfer: 10 days mint 30 ARK, and those
    /// tokens move.
    function test_patched_claimPaysThreePerDay() public {
        Arkouda arkouda = new Arkouda();
        arkouda.mintNft(address(this), 1, 1);
        arkouda.claimReward(1);

        assertEq(arkouda.BASE_REWARD(), 3 ether, "spec constant");
        assertEq(arkouda.lastDays(), 10, "days held");
        assertEq(arkouda.lastReward(), 30 ether, "30 ARK minted");
        assertEq(arkouda.balanceOf(address(this)), 30 ether, "balance");
        assertEq(arkouda.totalSupply(), 30 ether, "supply");

        assertTrue(arkouda.transfer(ATTACKER, 10 ether), "transfer");
        assertEq(arkouda.balanceOf(address(this)), 20 ether, "sender left");
        assertEq(arkouda.balanceOf(ATTACKER), 10 ether, "recipient got");

        // A second claim on the same day pays nothing: acquiredAt was reset.
        arkouda.claimReward(1);
        assertEq(arkouda.lastDays(), 0, "same-day claim");
        assertEq(arkouda.lastReward(), 0, "no extra mint");
        assertEq(arkouda.balanceOf(address(this)), 20 ether, "balance unchanged");
    }
}
