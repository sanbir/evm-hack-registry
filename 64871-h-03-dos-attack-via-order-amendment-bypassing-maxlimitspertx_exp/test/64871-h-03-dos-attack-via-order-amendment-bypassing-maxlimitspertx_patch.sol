// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLOB.amend() calls
// incrementLimitsPlaced(msg.sender) when the amendment moves the order to a new price,
// the mitigation recommended in Code4rena 2025-07 GTE H-03. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx.sol";

// Patch verification for finding 64871 (GTE CLOB amend() bypasses maxLimitsPerTx).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64871-h-03-dos-attack-via-order-amendment-bypassing-maxlimitspertx_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmendLimitPatchTest is Test {
    /// Same attack, patched CLOB: after the two posts that fill maxLimitsPerTx, the first
    /// amend to a new price reverts, so the 50-amend flood never happens.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        CLOB clob = exploit.clob();
        assertEq(clob.maxLimitsPerTx(), 2, "setup: DOS guard is 2 limits per tx");

        vm.expectRevert(CLOB.LimitsPlacedExceedsMax.selector);
        exploit.run();

        // No book churn at all: the whole run() is rolled back.
        assertEq(exploit.amendsDone(), 0, "no amend got through");
        assertFalse(exploit.bypassWorked(), "bypass did not work");
        assertEq(clob.distinctPricesTouched(), 0, "no price level touched");
        assertEq(clob.limitsPlaced(address(exploit)), 0, "limits counter rolled back");
        for (uint256 i = 0; i < 50; i++) {
            assertEq(clob.ordersAtPrice(200 + i), 0, "no order at an amended price");
        }
    }

    /// With the cap already reached, a single amend to a new price is refused: moving an
    /// order is counted like posting one.
    function test_patched_amendToNewPriceCountsAgainstCap() public {
        CLOB clob = new CLOB(2);
        uint256 id = clob.postLimitOrder(address(this), 100, 1e18);
        clob.postLimitOrder(address(this), 101, 1e18);
        assertEq(clob.limitsPlaced(address(this)), 2, "cap reached by posts");

        vm.expectRevert(CLOB.LimitsPlacedExceedsMax.selector);
        clob.amend(address(this), id, 200, 1e18);

        (, uint256 price,,) = clob.orders(id);
        assertEq(price, 100, "order stays at its price");
        assertEq(clob.ordersAtPrice(200), 0, "no new level");
    }

    /// Honest users still amend: a price move within the cap works and uses one slot, and an
    /// amount-only amend (same price, no new book position) is free even at the cap.
    function test_patched_honestAmendsStillWork() public {
        CLOB clob = new CLOB(2);
        uint256 id = clob.postLimitOrder(address(this), 100, 1e18);
        assertEq(clob.limitsPlaced(address(this)), 1, "one post");

        clob.amend(address(this), id, 150, 2e18);
        (, uint256 price, uint256 amount,) = clob.orders(id);
        assertEq(price, 150, "order moved to 150");
        assertEq(amount, 2e18, "amount updated");
        assertEq(clob.ordersAtPrice(100), 0, "old level vacated");
        assertEq(clob.ordersAtPrice(150), 1, "new level holds the order");
        assertEq(clob.limitsPlaced(address(this)), 2, "price move used one slot");

        // At the cap, changing only the amount is still allowed and costs nothing.
        clob.amend(address(this), id, 150, 3e18);
        (, price, amount,) = clob.orders(id);
        assertEq(price, 150, "price unchanged");
        assertEq(amount, 3e18, "amount-only amend applied at the cap");
        assertEq(clob.limitsPlaced(address(this)), 2, "amount-only amend is free");

        // A new transaction (the model's per-tx reset) allows a price move again.
        clob.resetTxLimits(address(this));
        clob.amend(address(this), id, 160, 3e18);
        (, price,,) = clob.orders(id);
        assertEq(price, 160, "moved again after reset");
    }
}
