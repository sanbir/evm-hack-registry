// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): depositRewards rejects a
// deposit whose remainder exceeds 1% of the amount, the cap Paladin shipped for
// finding 61563 (Valkyrie commit 74060d7). Everything else is the vulnerable file,
// including the Exploit, the run it performs, and LogicFixed.
import "../patch/src/test/61563-precision-loss-can-result-in-funds-becoming-stuck-in-incenti.sol";

// Patch verification for finding 61563 (rate = amount / duration strands the remainder).
// The control (the sole staker claims 6048000 of 11235955 and 5187955 stay in the
// logic on the original code) is the PoC's own test,
// test/61563-precision-loss-can-result-in-funds-becoming-stuck-in-incenti_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61563PatchTest is Test {
    /// Same run, patched Logic: the 11235955 deposit over 10 weeks leaves a remainder
    /// of 5187955, more than 1% of the amount, so depositRewards reverts dust and
    /// nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token reward = e.reward();
        Logic logic = e.logic();

        vm.expectRevert(bytes("dust"));
        e.run();

        // run() rolled back: nothing minted, deposited, or claimed.
        assertEq(reward.balanceOf(address(logic)), 0, "logic holds no WBTC");
        assertEq(reward.balanceOf(address(e)), 0, "staker holds no WBTC");
        assertEq(e.paid(), 0, "no claim paid");
        assertEq(e.stuck(), 0, "nothing recorded as stuck");
        assertEq(logic.ratePerSec(), 0, "rate not stored");
        assertEq(logic.funded(), 0, "deposit not recorded");
    }

    /// An honest deposit that divides evenly still streams in full. A remainder at
    /// most 1% of the amount is accepted; the report's 46% remainder is rejected.
    function test_patched_evenDepositStillPaysInFull() public {
        Token reward = new Token("Wrapped BTC", "WBTC", 8);
        Logic logic = new Logic(reward);
        logic.stake(1 ether);

        uint256 duration = 10 weeks;
        uint256 amount = 2 * duration; // rate 2, remainder 0
        reward.mint(address(this), amount);
        reward.approve(address(logic), amount);
        logic.depositRewards(amount, duration);
        assertEq(logic.ratePerSec(), 2, "even deposit stores rate 2");
        assertEq(reward.balanceOf(address(logic)), amount, "logic holds the deposit");

        logic.advance(duration);
        uint256 paid = logic.claim();
        assertEq(paid, amount, "claim pays the full even deposit");
        assertEq(reward.balanceOf(address(this)), amount, "staker received every unit");
        assertEq(reward.balanceOf(address(logic)), 0, "nothing stuck after an even deposit");

        // Remainder of 1% is accepted (60480 / 6108480).
        uint256 dustOkAmount = duration + 60_480;
        reward.mint(address(this), dustOkAmount);
        reward.approve(address(logic), dustOkAmount);
        logic.depositRewards(dustOkAmount, duration);
        assertEq(logic.ratePerSec(), 1, "1% remainder still stores rate 1");
        assertEq(reward.balanceOf(address(logic)), dustOkAmount, "logic holds the 1% deposit");

        // The finding's deposit is rejected and pulls nothing further.
        uint256 reportAmount = 11_235_955;
        reward.mint(address(this), reportAmount);
        reward.approve(address(logic), reportAmount);
        vm.expectRevert(bytes("dust"));
        logic.depositRewards(reportAmount, duration);
        assertEq(reward.balanceOf(address(logic)), dustOkAmount, "rejected deposit left the prior balance");
        assertEq(reward.balanceOf(address(this)), amount + reportAmount, "depositor still holds the rejected amount");
    }
}
