// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GatewayRegistry.unregister
// also runs `delete stakes[peerIdHash]`, the fix Subsquid shipped in commit 2649d5b
// ("fix gateway bugs (#37)"). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol";

// Patch verification for finding 31545 (Pashov C-01, Subsquid GatewayRegistry).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_exp.sol.
//
// Run offline: forge test --offline -vv
contract GatewayRegistryPatchTest is Test {
    uint256 internal constant REPLAY_BLOCK = 301;
    uint256 internal constant STAKE = 100e18;

    /// Same attack, patched registry: unregister deletes the stake row, so the run's
    /// check that the row survived reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.roll(REPLAY_BLOCK);
        Exploit e = new Exploit();
        MiniToken sqd = e.sqd();
        GatewayRegistry reg = e.reg();
        assertEq(sqd.balanceOf(address(reg)), 2 * STAKE, "setup: registry holds two stakes");

        vm.expectRevert(bytes("stakes array survived unregister"));
        e.run();

        assertEq(sqd.balanceOf(address(reg)), 2 * STAKE, "registry keeps both stakes");
        assertEq(sqd.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.secondPayout(), 0, "no second payout");
        emit log_named_decimal_uint("registry SQD after the blocked run", sqd.balanceOf(address(reg)), 18);
    }

    /// The same steps, made one by one by the operator: the first unstake is the
    /// legitimate withdrawal, and after unregister + re-register the second unstake
    /// reverts, so the other gateway's 100 SQD stays in the registry and can be withdrawn.
    function test_patched_secondUnstakeReverts() public {
        vm.roll(REPLAY_BLOCK);
        Exploit e = new Exploit();
        MiniToken sqd = e.sqd();
        GatewayRegistry reg = e.reg();
        address alice = address(e);

        vm.startPrank(alice);
        reg.unstake(bytes("alice"), STAKE);
        assertEq(sqd.balanceOf(alice), STAKE, "first unstake pays the real stake");
        reg.unregister(bytes("alice"));
        assertEq(reg.stakeCount(bytes("alice")), 0, "fix deleted the stake row");
        reg.register(bytes("alice"), "", address(0x6a7e));
        assertEq(reg.unstakeable(bytes("alice")), 0, "nothing unstakeable after re-register");
        vm.expectRevert(bytes("Not enough funds to unstake"));
        reg.unstake(bytes("alice"), STAKE);
        vm.stopPrank();

        assertEq(sqd.balanceOf(alice), STAKE, "operator keeps only its own 100 SQD");
        assertEq(sqd.balanceOf(address(reg)), STAKE, "other gateway's 100 SQD still in the registry");

        address otherOp = address(e.other());
        vm.prank(otherOp);
        reg.unstake(bytes("other"), STAKE);
        assertEq(sqd.balanceOf(otherOp), STAKE, "other gateway withdraws its 100 SQD");
        assertEq(sqd.balanceOf(address(reg)), 0, "registry settled exactly");
    }

    /// Honest flow through the patched unregister: a re-registered peerId starts with
    /// no stake rows, can stake again, and can unstake exactly what it staked once mature.
    function test_patched_reRegisterAndStakeAgainWorks() public {
        MiniToken sqd = new MiniToken("Subsquid", "SQD");
        MockRouter router = new MockRouter();
        GatewayRegistry reg = new GatewayRegistry(sqd, router);
        sqd.mint(address(this), 300e18);
        sqd.approve(address(reg), type(uint256).max);
        vm.roll(REPLAY_BLOCK);

        reg.register(bytes("alice"), "", address(0x6a7e));
        reg.stake(bytes("alice"), STAKE, 200);
        assertEq(reg.unstakeable(bytes("alice")), STAKE, "matured stake is unstakeable");
        vm.expectRevert(bytes("Gateway has staked tokens"));
        reg.unregister(bytes("alice"));
        reg.unstake(bytes("alice"), STAKE);
        reg.unregister(bytes("alice"));
        assertEq(reg.stakeCount(bytes("alice")), 0, "rows cleared on unregister");

        reg.register(bytes("alice"), "", address(0x6a7e));
        reg.stake(bytes("alice"), 50e18, 200);
        assertEq(reg.stakeCount(bytes("alice")), 1, "only the new row");
        assertEq(reg.totalStakedOf(bytes("alice")), 50e18, "new totalStaked");
        assertEq(reg.unstakeable(bytes("alice")), 50e18, "only the new stake is unstakeable");
        vm.expectRevert(bytes("Not enough funds to unstake"));
        reg.unstake(bytes("alice"), STAKE);
        reg.unstake(bytes("alice"), 50e18);
        assertEq(sqd.balanceOf(address(this)), 300e18, "every SQD returned once, none twice");
        assertEq(sqd.balanceOf(address(reg)), 0, "registry empty");
    }
}
