// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenRewards._depositRewards
// burns any token when totalShares is 0, as Peapods shipped in commit b78912e.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable.sol";

// Patch verification for finding 52748 (leave-as-paired deposit reverts with no stakers).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52748PatchTest is Test {
    address internal constant DEAD = address(0xdead);

    /// Same Exploit, patched TokenRewards: the 10 DAI fee is burned, debond returns
    /// the 100 PEAS, and run()'s require(debondReverted) fails. Replaying the same
    /// bond / fee / debond steps then shows the PEAS are no longer stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20Mini peas = e.peas();
        ERC20Mini paired = e.paired();
        Pod pod = e.pod();

        vm.expectRevert(bytes("debond"));
        e.run();

        // run() rolled back. Replay the same sequence the exploit uses.
        peas.mint(address(this), 100 ether);
        peas.approve(address(pod), 100 ether);
        pod.bond(100 ether);
        paired.mint(address(e.pool()), 1 ether);
        paired.mint(address(pod), 10 ether);

        pod.debond(100 ether);

        assertEq(peas.balanceOf(address(this)), 100 ether, "user recovered PEAS");
        assertEq(peas.balanceOf(address(pod)), 0, "pod empty");
        assertEq(pod.bonded(address(this)), 0, "bond cleared");
        assertEq(paired.balanceOf(DEAD), 10 ether, "paired fees burned");
        assertEq(e.rewards().totalShares(), 0, "still no stakers");

        console2.log("PEAS returned", peas.balanceOf(address(this)));
        console2.log("PEAS left on pod", peas.balanceOf(address(pod)));
        console2.log("DAI burned", paired.balanceOf(DEAD));
    }

    /// Honest bond and debond still work with LEAVE_AS_PAIRED_LP_TOKEN set and
    /// nobody staked: fees are burned and the bonded PEAS come back.
    function test_patched_debondReturnsPeasWhenNobodyIsStaked() public {
        ERC20Mini peas = new ERC20Mini("PEAS");
        ERC20Mini paired = new ERC20Mini("DAI");
        ERC20Mini reward = new ERC20Mini("RWD");
        ERC20Mini pool = new ERC20Mini("LP");
        TokenRewards rewards = new TokenRewards(address(paired), address(reward), address(this), true, false);
        Pod pod = new Pod(peas, paired, pool, rewards);

        peas.mint(address(this), 100 ether);
        peas.approve(address(pod), 100 ether);
        pod.bond(100 ether);
        paired.mint(address(pool), 1 ether);
        paired.mint(address(pod), 10 ether);

        pod.debond(100 ether);

        assertEq(peas.balanceOf(address(this)), 100 ether, "user recovered PEAS");
        assertEq(peas.balanceOf(address(pod)), 0, "pod empty");
        assertEq(pod.bonded(address(this)), 0, "bond cleared");
        assertEq(paired.balanceOf(DEAD), 10 ether, "10 DAI burned");
        assertEq(rewards.totalShares(), 0, "no stakers");
        assertFalse(rewards.burnWhenNoStakers(), "exploit flag unused");
    }
}
