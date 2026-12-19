// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: MintingHub.end() pays 2% of the bid, not 2% of price * size
// (Frankencoin commit 37bc6656c4). The Exploit and its run() are unchanged.
import "../patch/src/test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol";

// The control (the same run() succeeds on the original code) is
// test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract ChallengerRewardPatchTest is Test {
    /// Same run() against the patched hub. The reward is 0, so the exploit's
    /// own balance check reverts and the reserve is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Frankencoin zchf = exp.zchf();
        Equity equity = exp.equity();

        assertEq(zchf.balanceOf(address(exp)), 0, "attacker starts at 0");
        assertEq(zchf.balanceOf(address(equity)), exp.RESERVE_SEED(), "reserve seeded");
        assertEq(zchf.totalSupply(), exp.RESERVE_SEED(), "supply is the reserve");

        vm.expectRevert(bytes("reward not received"));
        exp.run();

        assertEq(zchf.balanceOf(address(exp)), 0, "attacker still 0");
        assertEq(zchf.balanceOf(address(equity)), exp.RESERVE_SEED(), "reserve kept 5000 ZCHF");
        assertEq(zchf.totalSupply(), exp.RESERVE_SEED(), "nothing minted");
        assertEq(exp.pos().price(), 1e18, "price write rolled back");
        assertEq(exp.pos().challengedAmount(), 0, "no open challenge");
    }

    /// An owner can still reprice, and a challenge with no bid still closes.
    /// The challenger is paid 0, not 2% of the new price.
    function test_patched_zeroBidChallengeLeavesReserve() public {
        Exploit exp = new Exploit();
        Frankencoin zchf = exp.zchf();
        Equity equity = exp.equity();
        MintingHub hub = exp.hub();
        Position pos = exp.pos();

        vm.prank(address(exp));
        pos.adjustPrice(2e18);
        assertEq(pos.price(), 2e18, "owner can still set the price");

        uint256 id = hub.launchChallenge(pos, 1e18);
        hub.end(id);

        // Old formula: volume = 2e18, reward = 2e18 * 2% = 0.04 ZCHF, taken from the reserve.
        assertEq(zchf.balanceOf(address(this)), 0, "challenger paid 0");
        assertEq(zchf.balanceOf(address(exp)), 0, "owner paid 0");
        assertEq(zchf.balanceOf(address(equity)), exp.RESERVE_SEED(), "reserve still 5000 ZCHF");
        assertEq(zchf.totalSupply(), exp.RESERVE_SEED(), "supply unchanged");
        assertEq(pos.challengedAmount(), 0, "challenge closed");
        assertEq(pos.price(), 2e18, "price kept");
    }
}
