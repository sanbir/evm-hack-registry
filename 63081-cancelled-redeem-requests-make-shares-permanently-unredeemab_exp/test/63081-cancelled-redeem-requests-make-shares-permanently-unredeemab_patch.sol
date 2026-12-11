// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperVaultStrategy.cancelRedeem
// no longer runs `delete superVaultState[controller]`; it resets only the pending-request
// fields (pendingRedeemRequest, averageRequestPPS), as Superform shipped in v2-periphery
// commit 3eaca330 ("fix(#45): safe cancel"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab.sol";

// Patch verification for finding 63081 (cancelled redeem wipes the controller's
// accumulators, so the shares can never be redeemed again).
// The control (the shares are frozen on the original code) is the PoC's own test,
// test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63081PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x0000000000000000000000000000000000000a11;

    uint256 internal constant DEPOSIT_ASSETS = 100 ether;
    uint256 internal constant DEPOSIT_SHARES = 100 ether;

    /// Same run, patched strategy: the re-requested redeem is fulfilled, so the exploit's
    /// check that fulfill reverted fails and nothing is recorded as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("harm not reproduced: fulfill did not revert"));
        e.run();

        // The whole run was rolled back: no LOCKED-SHARES marked to the sink.
        assertFalse(e.fulfillReverted(), "fulfill did not revert");
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked as locked");
        assertEq(e.lockedInStrategy(), 0, "nothing frozen");
        assertEq(e.markerAddr(), address(0), "marker deployment rolled back");

        // The exploit's exact sequence, step by step against the patched strategy.
        MiniToken asset = new MiniToken("Vault Asset", "ASSET");
        SuperVaultStrategy strat = new SuperVaultStrategy(address(asset));
        asset.mint(address(strat), DEPOSIT_ASSETS);

        strat.handleDeposit(USER, DEPOSIT_ASSETS, DEPOSIT_SHARES);
        strat.requestRedeem(USER, DEPOSIT_SHARES);
        strat.cancelRedeem(USER);

        // Cancel cleared the request but kept the cost basis that backs the shares.
        (uint256 pending,, uint256 avgPPS, uint256 accShares, uint256 accCostBasis,) = strat.superVaultState(USER);
        assertEq(pending, 0, "pending request cleared");
        assertEq(avgPPS, 0, "request PPS cleared");
        assertEq(accShares, DEPOSIT_SHARES, "accumulatorShares preserved");
        assertEq(accCostBasis, DEPOSIT_ASSETS, "accumulatorCostBasis preserved");

        strat.requestRedeem(USER, DEPOSIT_SHARES);
        strat.fulfillRedeem(USER, DEPOSIT_SHARES, USER);

        // The user gets the full 100e18 backing; nothing stays frozen in the strategy.
        assertEq(asset.balanceOf(USER), DEPOSIT_ASSETS, "user redeemed the full backing");
        assertEq(asset.balanceOf(address(strat)), 0, "nothing frozen in the strategy");
        console2.log("patched: assets paid to the user after cancel + re-request");
        console2.log(asset.balanceOf(USER));
    }

    /// Honest flows through the patched cancel: a cancel only undoes the pending request,
    /// a second cancel has nothing to cancel, and partial redeems afterwards draw the
    /// accumulators down pro rata and pay out exactly the deposited backing.
    function test_patched_cancelKeepsAccountingForLaterRedeems() public {
        MiniToken asset = new MiniToken("Vault Asset", "ASSET");
        SuperVaultStrategy strat = new SuperVaultStrategy(address(asset));
        asset.mint(address(strat), DEPOSIT_ASSETS);

        strat.handleDeposit(USER, DEPOSIT_ASSETS, DEPOSIT_SHARES);
        strat.requestRedeem(USER, 40 ether);
        strat.requestRedeem(USER, 20 ether); // aggregated into one pending request of 60
        (uint256 pending,,,,,) = strat.superVaultState(USER);
        assertEq(pending, 60 ether, "pending aggregated");

        strat.cancelRedeem(USER);
        (pending,,,,,) = strat.superVaultState(USER);
        assertEq(pending, 0, "cancel cleared the request");

        // Nothing left to cancel: the guard still works.
        vm.expectRevert(SuperVaultStrategy.REQUEST_NOT_FOUND.selector);
        strat.cancelRedeem(USER);

        // Redeem 40 of the 100 shares, then the remaining 60.
        strat.requestRedeem(USER, 40 ether);
        strat.fulfillRedeem(USER, 40 ether, USER);
        (, , , uint256 accShares, uint256 accCostBasis,) = strat.superVaultState(USER);
        assertEq(asset.balanceOf(USER), 40 ether, "first redeem pays 40");
        assertEq(accShares, 60 ether, "60 shares left");
        assertEq(accCostBasis, 60 ether, "60 cost basis left");

        strat.requestRedeem(USER, 60 ether);
        strat.fulfillRedeem(USER, 60 ether, USER);
        (pending,,, accShares, accCostBasis,) = strat.superVaultState(USER);
        assertEq(asset.balanceOf(USER), DEPOSIT_ASSETS, "user redeemed everything");
        assertEq(asset.balanceOf(address(strat)), 0, "strategy emptied");
        assertEq(pending, 0, "no pending request");
        assertEq(accShares, 0, "accumulator fully drawn down");
        assertEq(accCostBasis, 0, "cost basis fully drawn down");

        // Redeeming more than was deposited still fails.
        strat.requestRedeem(USER, 1 ether);
        vm.expectRevert(SuperVaultStrategy.INSUFFICIENT_SHARES.selector);
        strat.fulfillRedeem(USER, 1 ether, USER);
    }
}
