// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import "../patch/src/test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst.sol";

/// Patched SymmStaking: rewardPerToken scales by 10^(18 - decimals) and claim
/// divides that factor back out (SYMM-IO/token#6). The control is the original
/// test in test/55104-h-1-usdc-rewards-will-not-be-distributed-if-updaterewardsst_exp.sol.
contract PoC_55104_Patch is Test {
    uint256 internal constant STAKE = 1_000_000e18;
    uint256 internal constant REWARD = 1_209_600_000;
    uint256 internal constant WEEK = 7 days;
    address internal constant VICTIM = address(0xA11CE);

    /// Same Exploit.run() after 498s. The run still requires a zero increment, which
    /// the scaled accrual no longer produces, so the poke reverts and the victim can
    /// claim the 996_000 USDC-wei that accrued.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.warp(block.timestamp + 498);

        SymmStaking staking = exp.staking();
        MockERC20 usdc = exp.usdc();
        assertEq(usdc.balanceOf(address(staking)), REWARD, "reward still funded");
        assertEq(staking.getScalingFactor(address(usdc)), 1e12, "USDC scale");

        vm.expectRevert(bytes("increment should truncate to 0"));
        exp.run();

        (,, uint256 rate, uint256 lastUpdated, uint256 perToken) = staking.rewardState(address(usdc));
        assertEq(rate, 2000, "rate");
        assertEq(perToken, 0, "poke rolled back");
        assertEq(block.timestamp - lastUpdated, 498, "window intact");
        assertEq(usdc.balanceOf(address(staking)), REWARD, "no USDC left the contract");
        assertEq(usdc.balanceOf(VICTIM), 0, "victim not paid yet");

        vm.prank(VICTIM);
        staking.claimRewards();
        assertEq(usdc.balanceOf(VICTIM), 996_000, "victim claims the 498s accrual");
        assertEq(usdc.balanceOf(address(staking)), REWARD - 996_000, "remainder stays funded");
        console2.log("patched claim after reverted poke");
        console2.log(usdc.balanceOf(VICTIM));
    }

    /// The same 498s cadence for a full week. The victim is paid 1_209_599_999 of the
    /// 1_209_600_000 funded (1 wei stays behind from supply growing by 1 each poke).
    function test_patched_frequentUpdatesStillDistribute() public {
        MockERC20 symm = new MockERC20("SYMM", "SYMM", 18);
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        SymmStaking staking = new SymmStaking();
        staking.initialize(address(this), address(symm));
        staking.configureRewardToken(address(usdc), true);
        assertEq(staking.tokenDecimals(address(usdc)), 6, "decimals stored");
        assertEq(staking.getScalingFactor(address(usdc)), 1e12, "scale");

        address griefer = address(0xB0B);
        symm.mint(VICTIM, STAKE);
        symm.mint(griefer, 1 ether);
        vm.prank(VICTIM);
        symm.approve(address(staking), type(uint256).max);
        vm.prank(griefer);
        symm.approve(address(staking), type(uint256).max);
        vm.prank(VICTIM);
        staking.deposit(STAKE, VICTIM);

        usdc.mint(address(this), REWARD);
        usdc.approve(address(staking), type(uint256).max);
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(usdc);
        amounts[0] = REWARD;
        staking.notifyRewardAmount(tokens, amounts);
        (,, uint256 rate,,) = staking.rewardState(address(usdc));
        assertEq(rate, 2000, "rate");

        for (uint256 elapsed; elapsed < WEEK;) {
            uint256 step = WEEK - elapsed;
            if (step > 498) step = 498;
            vm.warp(block.timestamp + step);
            vm.prank(griefer);
            staking.deposit(1, griefer);
            elapsed += step;
        }

        vm.prank(VICTIM);
        staking.claimRewards();
        assertEq(usdc.balanceOf(VICTIM), 1_209_599_999, "week of 498s pokes still pays");
        assertEq(usdc.balanceOf(address(staking)), 1, "1 wei of rounding left");
        assertEq(staking.pendingRewards(address(usdc)), 1, "pending matches the dust");
        console2.log("patched week payout");
        console2.log(usdc.balanceOf(VICTIM));
    }

    /// An 18-decimal reward uses scale 1. One second at 1 token/sec pays exactly 1 token.
    function test_patched_eighteenDecimalRewardStillClaims() public {
        MockERC20 symm = new MockERC20("SYMM", "SYMM", 18);
        MockERC20 reward = new MockERC20("R18", "R18", 18);
        SymmStaking staking = new SymmStaking();
        staking.initialize(address(this), address(symm));
        staking.configureRewardToken(address(reward), true);
        assertEq(staking.getScalingFactor(address(reward)), 1, "no extra scale");

        symm.mint(VICTIM, STAKE);
        vm.prank(VICTIM);
        symm.approve(address(staking), type(uint256).max);
        vm.prank(VICTIM);
        staking.deposit(STAKE, VICTIM);

        uint256 amount = WEEK * 1e18;
        reward.mint(address(this), amount);
        reward.approve(address(staking), type(uint256).max);
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(reward);
        amounts[0] = amount;
        staking.notifyRewardAmount(tokens, amounts);

        vm.warp(block.timestamp + 1);
        vm.prank(VICTIM);
        staking.claimRewards();
        assertEq(reward.balanceOf(VICTIM), 1e18, "1 token after 1 second");
        console2.log("18-decimal claim");
        console2.log(reward.balanceOf(VICTIM));
    }
}
