// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PerpMarket values the
// trader's existing position at its close-out price (the skew without the
// trader's own position) in both fillOrder's margin check and marginBalanceUsd(),
// so the trader's own price impact never counts as margin. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {MockToken, PerpMarket, Exploit} from "../patch/src/test/38003-draining-the-protocol-fully-codehawks-zaros-git.sol";

// Patch verification for finding 38003 (Zaros, self-referential margin balance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38003-draining-the-protocol-fully-codehawks-zaros-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract DrainingTheProtocolPatchTest is Test {
    uint256 constant DEPOSIT = 1_000_000;
    uint256 constant POOL = 500_000;

    /// Same attack, patched market: order 2 (+60,000) is no longer paid for by its own
    /// price impact, so it fails the margin check and the whole run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.token();
        PerpMarket market = exploit.market();
        assertEq(token.balanceOf(address(market)), POOL, "setup: other depositors' pool");
        assertEq(token.balanceOf(address(exploit)), DEPOSIT, "setup: attacker's real deposit");

        vm.expectRevert(bytes("insufficient margin"));
        exploit.run();

        // Nothing left the market: the attacker keeps exactly its own 1,000,000 and the
        // other depositors' 500,000 pool is untouched.
        assertEq(token.balanceOf(address(exploit)), DEPOSIT, "attacker holds only its own deposit");
        assertEq(token.balanceOf(address(market)), POOL, "pool intact");
        assertEq(market.size(), 0, "no position opened");
        assertEq(market.collateral(), 0, "no collateral booked");
        assertFalse(market.liquidated(), "no liquidation");
    }

    /// The fix is not specific to the PoC's order sizes: growing the position in many
    /// small steps (each order's PnL valued before its own impact would still let this
    /// compound) stops once real collateral is used up, and self-liquidation then
    /// returns LESS than the deposit.
    function test_patched_smallStepGrowthStaysBelowDeposit() public {
        MockToken token = new MockToken();
        PerpMarket market = new PerpMarket(token);
        token.mint(address(market), POOL);
        token.mint(address(this), DEPOSIT);
        market.deposit(DEPOSIT);

        uint256 orders;
        for (uint256 i; i < 200; ++i) {
            try market.fillOrder(10_000) {
                ++orders;
            } catch Error(string memory reason) {
                assertEq(reason, "insufficient margin");
                break;
            }
        }
        emit log_named_uint("orders accepted", orders);
        assertEq(orders, 7, "growth stops after 7 x 10,000");
        assertEq(market.size(), 70_000);

        uint256 remainder = market.liquidate();
        market.withdraw(address(this), remainder);
        emit log_named_uint("withdrawn after self-liquidation", remainder);

        assertEq(remainder, 362_550, "remainder after liquidation");
        assertLt(token.balanceOf(address(this)), DEPOSIT, "no profit over the real deposit");
        assertGe(token.balanceOf(address(market)), POOL, "other depositors' pool still fully backed");
    }

    /// Honest use still works: orders within real collateral fill, losses from the
    /// trader's own price impact are counted, an oversized order is rejected, and
    /// collateral can be withdrawn.
    function test_patched_honestTraderStillTrades() public {
        MockToken token = new MockToken();
        PerpMarket market = new PerpMarket(token);
        token.mint(address(this), DEPOSIT);
        market.deposit(DEPOSIT);

        market.fillOrder(10_000); // fills at 1001
        market.fillOrder(10_000); // fills at 1002
        assertEq(market.size(), 20_000, "position grown");
        assertEq(market.costBasis(), 20_030_000, "cost basis");
        // valued at the close-out price 1000: 1,000,000 + 20,000 * 1000 - 20,030,000
        assertEq(market.marginBalanceUsd(), 970_000, "margin balance counts the impact cost");

        // 120,000 at 1012 needs 1,214,400 of margin; the account has 970,000
        vm.expectRevert(bytes("insufficient margin"));
        market.fillOrder(100_000);

        market.withdraw(address(this), 100_000);
        assertEq(token.balanceOf(address(this)), 100_000, "withdrawal paid");
        assertEq(market.collateral(), 900_000, "collateral reduced");
    }
}
