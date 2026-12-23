// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimFees now takes a
// minAmounts array and reverts when a fee-token balance is below the caller's
// minimum, before payoutAmount is pulled. Spearbit recommended this array check.
// The Exploit runs the same sequence (sweep, 1 wei donation, victim claim); each
// payer now passes minAmounts = [1,000], the amount of fees it pays for.
import "../patch/src/test/52868-feecollectorclaimfees-lacks-slippage-protection-leading-to-l.sol";

// Patch verification for finding 52868 (FeeCollector.claimFees lacks slippage protection).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52868-feecollectorclaimfees-lacks-slippage-protection-leading-to-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52868PatchTest is Test {
    /// Same attack, patched collector: the first claim still takes the 1,000 fees, but
    /// the victim's claim against 1 wei of dust fails the minAmounts check and reverts
    /// with "slippage" before payoutAmount is pulled, so the victim never pays 1,000
    /// payout tokens for 1 wei of fees.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 feeToken = e.feeToken();
        Erc20 payout = e.payout();
        FeeCollector buggy = e.buggy();
        Payer attacker = e.attacker();
        Payer victim = e.victim();
        Harm harm = e.harm();

        assertEq(feeToken.balanceOf(address(buggy)), e.PAYOUT(), "setup: collector holds 1000 fees");
        assertEq(payout.balanceOf(address(victim)), e.PAYOUT(), "setup: victim holds 1000 payout");

        vm.expectRevert(bytes("slippage"));
        e.run();

        assertEq(feeToken.balanceOf(address(buggy)), e.PAYOUT(), "fees stay on the collector");
        assertEq(payout.balanceOf(address(victim)), e.PAYOUT(), "victim keeps the payout");
        assertEq(payout.balanceOf(address(attacker)), e.PAYOUT(), "attacker keeps the payout");
        assertEq(feeToken.balanceOf(address(victim)), 0, "victim received no dust");
        assertEq(harm.balanceOf(e.SINK()), 0, "no payout loss marked");

        console2.log("patched: collector fee balance");
        console2.log(feeToken.balanceOf(address(buggy)));
        console2.log("patched: victim payout left");
        console2.log(payout.balanceOf(address(victim)));
        console2.log("patched: harm marked");
        console2.log(harm.balanceOf(e.SINK()));
    }

    /// An honest caller who supplies matching minAmounts still pays payoutAmount and
    /// receives the full fee balance. A later claim whose minimum exceeds the remaining
    /// dust reverts before payout is taken.
    function test_patched_claimFeesHonorsMinAmounts() public {
        Erc20 fee = new Erc20("FEE");
        Erc20 payout = new Erc20("PAY");
        Receiver rewardReceiver = new Receiver();
        uint256 payoutAmount = 1000 ether;
        FeeCollector collector = new FeeCollector(address(payout), address(rewardReceiver), payoutAmount);

        fee.mint(address(collector), payoutAmount);
        payout.mint(address(this), payoutAmount);
        payout.approve(address(collector), type(uint256).max);

        address[] memory feeTokens = new address[](1);
        feeTokens[0] = address(fee);
        uint256[] memory minAmounts = new uint256[](1);
        minAmounts[0] = payoutAmount;

        collector.claimFees(address(this), feeTokens, minAmounts);
        assertEq(fee.balanceOf(address(this)), payoutAmount, "honest claim receives the fees");
        assertEq(payout.balanceOf(address(rewardReceiver)), payoutAmount, "payout reached the receiver");
        assertEq(fee.balanceOf(address(collector)), 0, "collector emptied");
        assertEq(payout.balanceOf(address(this)), 0, "caller paid payoutAmount");

        fee.mint(address(collector), 1);
        payout.mint(address(this), payoutAmount);
        minAmounts[0] = payoutAmount;
        vm.expectRevert(bytes("slippage"));
        collector.claimFees(address(this), feeTokens, minAmounts);
        assertEq(fee.balanceOf(address(collector)), 1, "dust remains");
        assertEq(payout.balanceOf(address(this)), payoutAmount, "failing min does not take payout");
        assertEq(payout.balanceOf(address(rewardReceiver)), payoutAmount, "receiver unchanged");
    }
}
