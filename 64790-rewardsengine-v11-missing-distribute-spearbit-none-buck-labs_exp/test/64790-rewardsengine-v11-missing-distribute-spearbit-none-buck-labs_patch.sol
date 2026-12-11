// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsEngineV1_1 inherits
// RewardsEngineV1 instead of only RewardsStorage, so V1.1 is a strict superset of V1 and
// keeps distribute, fund and claim. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs.sol";

// Patch verification for finding 64790 (RewardsEngine V1.1 drops distribute).
// The control (the coupon is stuck on the original code) is the PoC's own test,
// test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64790PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant N = 1000 ether;

    /// Same run, patched V1.1: the runbook's distribute(1000) now succeeds on the upgraded
    /// proxy, so the run's check that it failed reverts. Then the same sequence, run
    /// without that check, credits and pays the beneficiary the full 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        RewardsProxy proxy = e.proxy();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("distribute still present"));
        e.run();

        // Rolled back: nothing was funded into the proxy, so nothing is stuck there.
        assertEq(token.balanceOf(address(proxy)), 0, "no coupon stuck");
        assertEq(e.claimed(), 0, "claimed unset");
        assertEq(e.stuck(), 0, "stuck unset");

        // The exact runbook sequence on the exploit's own contracts: V1 -> fund -> V1.1 -> distribute -> claimFor.
        token.mint(address(this), N);
        token.approve(address(proxy), N);
        proxy.upgradeTo(address(e.v1()));
        RewardsEngineV1(address(proxy)).initialize(token, ATTACKER);
        RewardsEngineV1(address(proxy)).fund(N);
        proxy.upgradeTo(address(e.v11()));
        (bool ok,) = address(proxy).call(abi.encodeWithSignature("distribute(uint256)", N));
        assertTrue(ok, "distribute is present on V1.1");
        assertEq(RewardsEngineV1_1(address(proxy)).pending(), 0, "pending moved");
        assertEq(RewardsEngineV1_1(address(proxy)).claimable(ATTACKER), N, "beneficiary credited");

        uint256 got = RewardsEngineV1_1(address(proxy)).claimFor(ATTACKER, ATTACKER);
        assertEq(got, N, "claimFor pays 1000");
        assertEq(token.balanceOf(ATTACKER), N, "beneficiary received 1000");
        assertEq(token.balanceOf(address(proxy)), 0, "nothing stuck in the proxy");

        console2.log("patched claimFor", got);
        console2.log("patched proxy left", token.balanceOf(address(proxy)));
    }

    /// The patched V1.1 serves every V1 entrypoint plus the new ones: fund and distribute
    /// after the upgrade, the user's own claim, batchClaimFor totals and claimFor to a
    /// different recipient; distribute keeps its COUPON bound.
    function test_patched_v1EntrypointsAndBatchClaimWork() public {
        RewardToken token = new RewardToken();
        RewardsEngineV1_1 v11 = new RewardsEngineV1_1();
        RewardsProxy proxy = new RewardsProxy();
        proxy.upgradeTo(address(v11));
        RewardsEngineV1_1 engine = RewardsEngineV1_1(address(proxy));

        token.mint(address(this), 2 * N);
        token.approve(address(proxy), 2 * N);
        engine.initialize(token, ATTACKER);
        engine.fund(2 * N);
        assertEq(engine.pending(), 2 * N, "funded");

        vm.expectRevert(bytes("COUPON"));
        engine.distribute(2 * N + 1);

        engine.distribute(N);
        address[] memory users = new address[](1);
        users[0] = ATTACKER;
        assertEq(engine.batchClaimFor(users), N, "batch total");

        vm.prank(ATTACKER);
        assertEq(engine.claim(), N, "V1 claim still works");
        assertEq(token.balanceOf(ATTACKER), N, "user paid by claim");

        engine.distribute(N);
        address recipient = address(0xBEEF);
        assertEq(engine.claimFor(ATTACKER, recipient), N, "claimFor to recipient");
        assertEq(token.balanceOf(recipient), N, "recipient paid");
        assertEq(engine.pending(), 0, "pending cleared");
        assertEq(token.balanceOf(address(proxy)), 0, "proxy emptied");
    }
}
