// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MontRewardManager.
// transferPlayerRewards no longer compares the 18-decimal MONT reward with the
// 6-decimal USDT total, the report's first recommendation (remove the cap).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou.sol";

// Patch verification for finding 38014 (Pashov, Dumont C-01: the house fee cap
// mechanism is flawed). The control (the player is paid 11800000 wei of MONT instead
// of 5000 ether on the original code) is the PoC's own test,
// test/38014-c-01-the-house-fee-cap-mechanism-is-flawed-pashov-audit-grou_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38014PatchTest is Test {
    /// Same run, patched manager: the player is credited the full 5000 ether, so the
    /// exploit's check that it was paid the capped 11800000 fails and the run reverts.
    /// The same reveal, made directly, pays the player 5000 ether of MONT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MONT mont = e.mont();
        MontRewardManager manager = e.manager();

        vm.expectRevert(bytes("capped"));
        e.run();

        // The run was rolled back: nothing was minted.
        assertEq(mont.balanceOf(address(this)), 0, "rolled back");
        assertEq(mont.totalSupply(), 0, "no supply");

        // The same reveal (bet 1000000, won 11800000, house fee 50000) pays in full.
        uint256 reward = manager.transferPlayerRewards(address(this), 1_000_000, 11_800_000, 50_000, true);
        assertEq(reward, 5000 ether, "full reward");
        assertEq(manager.uncapped(), 5000 ether, "formula");
        assertEq(manager.paid(), 5000 ether, "paid == formula");
        assertEq(mont.balanceOf(address(this)), 5000 ether, "player minted 5000 MONT");
        assertEq(manager.balances(address(this)), 5000 ether, "balance credited");
        assertGt(reward, 11_800_000, "not the USDT figure");
        console2.log("patched player MONT");
        console2.log(mont.balanceOf(address(this)));
    }

    /// The patched manager still prices rewards from the house fee: winners get the
    /// house edge, losers a tenth of the bet, 80% of it at price 8, balances and the
    /// MONT supply accumulate, and the result equals transferUncapped for the same inputs.
    function test_patched_rewardsFollowHouseFee() public {
        MONT mont = new MONT();
        MontRewardManager manager = new MontRewardManager(mont);
        address player = address(0xBEEF);
        address sink = address(0xC0FFEE);

        // Win: house fee = house edge 50000 -> 50000e18 * 8 / 10 / 8 = 5000e18.
        assertEq(manager.transferPlayerRewards(player, 1_000_000, 11_800_000, 50_000, true), 5000 ether, "win");
        assertEq(manager.transferUncapped(sink, 1_000_000, 50_000, true), 5000 ether, "same as uncapped");

        // Loss: house fee = bet / 10 = 100000 -> 10000e18, whatever the total passed in.
        assertEq(manager.transferPlayerRewards(player, 1_000_000, 0, 50_000, false), 10_000 ether, "loss");
        assertEq(manager.paid(), 10_000 ether, "paid");

        // A smaller win: house edge 8 -> 8e18 * 8 / 10 / 8 = 0.8e18.
        assertEq(manager.transferPlayerRewards(player, 100, 200, 8, true), 0.8 ether, "small win");

        assertEq(manager.balances(player), 15_000.8 ether, "balances accumulate");
        assertEq(mont.balanceOf(player), 15_000.8 ether, "minted to player");
        assertEq(mont.totalSupply(), 15_000.8 ether + 5000 ether, "supply = player + sink");
    }
}
