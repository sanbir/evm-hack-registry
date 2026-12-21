// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidityGauge skips
// the inverse-supply update, the integral-time advance and vesting while
// totalSupply is 0, matching MixBytes' check that totalSupply() > 0 before
// unsafe_div and keeping the empty interval open. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non.sol";

// Patch verification for finding 61923 (LiquidityGauge drops a reward interval
// when totalSupply is 0). The control (the attack succeeds on the original code)
// is the PoC's own test, test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61923PatchTest is Test {
    address internal constant STAKER = 0x6666666666666666666666666666666666666666;
    uint256 internal constant REWARD = 1000 ether;

    /// Same attack, patched gauge: the empty checkpoint leaves the interval open,
    /// the later staker is paid 1000, and the run's require(claimedAmt == 0) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidityGauge gauge = e.gauge();
        Token token = e.token();

        vm.expectRevert(bytes("nothing credited"));
        e.run();

        // run() rolled back: the gauge holds no leftover reward from the failed call.
        assertEq(token.balanceOf(address(gauge)), 0, "rolled back");
        assertEq(token.balanceOf(STAKER), 0, "staker unpaid after revert");

        // Replay the same fund / poke / deposit / claim sequence. The staker is paid.
        token.mint(address(this), REWARD);
        token.approve(address(gauge), REWARD);
        gauge.fund(REWARD);
        gauge.poke();
        gauge.deposit(STAKER, 1 ether);
        uint256 claimedAmt = gauge.claim(STAKER);
        uint256 stuck = token.balanceOf(address(gauge));

        assertEq(claimedAmt, REWARD, "staker paid");
        assertEq(stuck, 0, "nothing stuck");
        assertEq(token.balanceOf(STAKER), REWARD, "staker holds 1000");
        console2.log("patched claimed", claimedAmt);
        console2.log("patched stuck", stuck);
    }

    /// Honest flow: a share deposited before funding still earns the 1000, and a
    /// poke while someone is staked still vests and checkpoints.
    function test_patched_stakerStillReceivesRewards() public {
        Token token = new Token();
        LiquidityGauge gauge = new LiquidityGauge(token, true);

        gauge.deposit(STAKER, 1 ether);
        token.mint(address(this), REWARD);
        token.approve(address(gauge), REWARD);
        gauge.fund(REWARD);
        gauge.poke();

        uint256 claimedAmt = gauge.claim(STAKER);
        assertEq(claimedAmt, REWARD, "honest staker paid");
        assertEq(token.balanceOf(STAKER), REWARD, "paid");
        assertEq(token.balanceOf(address(gauge)), 0, "gauge empty");
        assertEq(gauge.totalSupply(), 1 ether, "share still staked");
        console2.log("honest claimed", claimedAmt);
    }
}
