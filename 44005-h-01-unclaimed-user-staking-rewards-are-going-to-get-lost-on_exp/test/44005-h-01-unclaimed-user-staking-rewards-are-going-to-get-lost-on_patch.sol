// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): stake() calls
// _updateRewards, which writes the pending USDC into credit and only then
// moves the checkpoints, the save-then-checkpoint step CSX shipped in
// StakedCSX._updateReward. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/44005-h-01-unclaimed-user-staking-rewards-are-going-to-get-lost-on.sol";

// Patch verification for finding 44005 (stake() wipes unclaimed staking rewards).
// The control (the second stake wipes 1000 USDC on the original code) is the PoC's
// own test, test/44005-h-01-unclaimed-user-staking-rewards-are-going-to-get-lost-on_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44005PatchTest is Test {
    /// Same attack, patched StakedCSX: the second stake keeps the 1000 USDC in
    /// credit, so the exploit's require(owedAfter == 0) reverts and the run is
    /// rolled back. Replaying the same steps then lets the staker claim the 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakedCSX staking = e.staking();
        Erc20 usdc = e.usdc();
        Erc20 csx = e.csx();

        assertEq(usdc.balanceOf(address(e)), 1000e18, "setup: user holds the 1000 USDC");
        assertEq(usdc.balanceOf(address(staking)), 0, "setup: staking holds no USDC yet");
        assertEq(staking.balanceOf(address(e)), 100e18, "setup: 100 sCSX");

        vm.expectRevert(bytes("second stake wiped the reward"));
        e.run();

        // run() rolled back with the failed require: the user still holds the 1000.
        assertEq(usdc.balanceOf(address(e)), 1000e18, "user still holds 1000 USDC");
        assertEq(usdc.balanceOf(address(staking)), 0, "staking holds 0");
        assertEq(staking.balanceOf(address(e)), 100e18, "still 100 sCSX");

        // Same sequence as run(), without the exploit's buggy asserts.
        vm.startPrank(address(e));
        usdc.approve(address(staking), 1000e18);
        staking.depositDividend(address(usdc), 1000e18);
        staking.distribute(false, true, false);
        (uint256 owedBefore,,) = staking.rewardOf(address(e));
        assertEq(owedBefore, 1000e18, "owed 1000 before the second stake");

        csx.approve(address(staking), 1); // constructor already approved max; keep the stake funded
        staking.stake(1);
        (uint256 owedAfter,,) = staking.rewardOf(address(e));
        assertEq(owedAfter, 1000e18, "second stake kept the 1000");
        assertEq(staking.credit(address(usdc), address(e)), 1000e18, "pending saved to credit");

        uint256 paid = staking.claim();
        vm.stopPrank();

        assertEq(paid, 1000e18, "claim pays 1000");
        assertEq(usdc.balanceOf(address(e)), 1000e18, "user received 1000");
        assertEq(usdc.balanceOf(address(staking)), 0, "nothing stuck");
        assertEq(staking.balanceOf(address(e)), 100e18 + 1, "second stake minted 1 wei");
    }

    /// An honest staker can stake again after a dividend and still claim the
    /// accrued USDC. A first stake with nothing pending still mints sCSX.
    function test_patched_secondStakeKeepsRewardsClaimable() public {
        Erc20 csx = new Erc20("CSX", "CSX");
        Erc20 weth = new Erc20("Wrapped Ether", "WETH");
        Erc20 usdc = new Erc20("USD Coin", "USDC");
        Erc20 usdt = new Erc20("Tether", "USDT");
        StakedCSX staking = new StakedCSX(csx, weth, usdc, usdt);

        csx.mint(address(this), 100e18 + 1);
        usdc.mint(address(this), 1000e18);
        csx.approve(address(staking), type(uint256).max);
        usdc.approve(address(staking), 1000e18);

        staking.stake(100e18);
        assertEq(staking.balanceOf(address(this)), 100e18, "first stake minted 100 sCSX");
        (uint256 owed0,,) = staking.rewardOf(address(this));
        assertEq(owed0, 0, "nothing pending after the first stake");

        staking.depositDividend(address(usdc), 1000e18);
        staking.distribute(false, true, false);
        (uint256 owed1,,) = staking.rewardOf(address(this));
        assertEq(owed1, 1000e18, "owed 1000 after distribute");

        staking.stake(1);
        (uint256 owed2,,) = staking.rewardOf(address(this));
        assertEq(owed2, 1000e18, "credit kept the 1000");
        assertEq(staking.balanceOf(address(this)), 100e18 + 1, "second stake minted 1 wei");

        uint256 paid = staking.claim();
        assertEq(paid, 1000e18, "claim pays 1000");
        assertEq(usdc.balanceOf(address(this)), 1000e18, "user received 1000");
        assertEq(usdc.balanceOf(address(staking)), 0, "nothing stuck");
        (uint256 owed3,,) = staking.rewardOf(address(this));
        assertEq(owed3, 0, "nothing left to claim");
    }
}
