// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): addValidator requires
// the minter, and _addValidator does not push an address that is already listed.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable.sol";

// Patch verification for finding 61822 (AgentNftV2.addValidator has no role, and
// mint pushes the founder again). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61822PatchTest is Test {
    address constant FOUNDER = 0x3333333333333333333333333333333333333333;
    address constant TREASURY = 0x4444444444444444444444444444444444444444;
    address constant OUTSIDER = 0x1111111111111111111111111111111111111111;
    address constant EXTRA = 0x5555555555555555555555555555555555555555;

    /// Same attack, patched AgentNftV2: the permissionless addValidator call
    /// reverts "minter", so mint never sees a pre-inserted founder, the list
    /// stays empty after the rolled-back run, and the founder is not shorted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AgentNftV2 nft = e.nft();
        Token token = e.token();
        AgentRewardV2 rewards = e.rewards();

        vm.expectRevert(bytes("minter"));
        e.run();

        assertEq(nft.validatorCount(1), 0, "no pre-insert");
        assertEq(nft.nextVirtualId(), 1, "mint rolled back");
        assertEq(rewards.validatorPoolRewards(), 0, "pool untouched");
        assertEq(token.balanceOf(TREASURY), 0, "treasury unpaid");
        assertEq(token.balanceOf(FOUNDER), 0, "founder unpaid");
        assertEq(token.balanceOf(address(rewards)), 0, "no rewards pulled");

        // Replay the same front-run + mint + distribute without the PoC's
        // buggy-value requires. The front-run still reverts, and an honest
        // mint afterwards pays the founder 500.
        Attacker attacker = e.attacker();
        uint256 id = nft.nextVirtualId();
        vm.expectRevert(bytes("minter"));
        attacker.frontRun(nft, id, FOUNDER);
        assertFalse(nft.isValidator(1, FOUNDER), "founder not listed early");

        vm.prank(address(e));
        nft.mint(1, FOUNDER);
        assertEq(nft.validatorCount(1), 1, "one validator");
        assertEq(nft.validatorAt(1, 0), FOUNDER, "founder once");

        token.mint(address(e), 1000 ether);
        vm.prank(address(e));
        token.approve(address(rewards), 1000 ether);
        vm.prank(address(e));
        rewards.distribute(1, 1000 ether, 100 ether);
        assertEq(rewards.validatorPoolRewards(), 500 ether, "one residual");
        vm.prank(address(e));
        rewards.withdrawValidatorPoolRewards(TREASURY);
        rewards.claim(FOUNDER);
        assertEq(token.balanceOf(TREASURY), 500 ether, "treasury 500");
        assertEq(token.balanceOf(FOUNDER), 500 ether, "founder 500");
        console2.log("patched founder", token.balanceOf(FOUNDER));
        console2.log("patched treasury", token.balanceOf(TREASURY));
    }

    /// Honest mint, reward split, and a later minter-only addValidator still work.
    /// An outsider cannot insert a validator, and a second insert of the same
    /// address does not grow the list.
    function test_patched_mintDistributeAndAddValidatorStillWork() public {
        Token token = new Token();
        AgentNftV2 nft = new AgentNftV2(address(this));

        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("minter"));
        nft.addValidator(1, FOUNDER);

        nft.mint(1, FOUNDER);
        assertEq(nft.validatorCount(1), 1, "mint lists founder");
        assertTrue(nft.isValidator(1, FOUNDER), "founder is validator");
        assertEq(nft.score(1, FOUNDER), 1, "score");

        nft.addValidator(1, EXTRA);
        assertEq(nft.validatorCount(1), 2, "minter adds a second validator");
        nft.addValidator(1, EXTRA);
        assertEq(nft.validatorCount(1), 2, "repeat add is a no-op");

        // mint's own insert path stays idempotent if the founder is already listed.
        AgentNftV2 nft2 = new AgentNftV2(address(this));
        nft2.addValidator(1, FOUNDER);
        nft2.mint(1, FOUNDER);
        assertEq(nft2.validatorCount(1), 1, "mint does not duplicate");

        // Honest one-validator reward split, same numbers as the PoC control.
        token.mint(address(this), 1000 ether);
        AgentNftV2 nftRewards = new AgentNftV2(address(this));
        AgentRewardV2 rewardsOne = new AgentRewardV2(token, nftRewards, address(this));
        nftRewards.mint(1, FOUNDER);
        token.approve(address(rewardsOne), 1000 ether);
        rewardsOne.distribute(1, 1000 ether, 100 ether);
        assertEq(rewardsOne.validatorPoolRewards(), 500 ether, "one residual");
        rewardsOne.withdrawValidatorPoolRewards(TREASURY);
        rewardsOne.claim(FOUNDER);
        assertEq(token.balanceOf(TREASURY), 500 ether, "treasury 500");
        assertEq(token.balanceOf(FOUNDER), 500 ether, "founder 500");
    }
}
