// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MarketUtils.claimCollateral
// reverts only when `adjustedClaimableAmount <= claimedAmount`, the comparison GMX shipped
// (gmx-synthetics commit e5e13fe). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/18637-h-11-collateral-cannot-be-claimed-due-to-inverted-comparison.sol";

// Patch verification for finding 18637 (GMX claimCollateral inverted comparison).
// The control (the claim reverts and the 1000 collateral stays in the market on the
// original code) is the PoC's own test,
// test/18637-h-11-collateral-cannot-be-claimed-due-to-inverted-comparison_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18637PatchTest is Test {
    address internal constant USER = 0x2222222222222222222222222222222222222222;
    uint256 internal constant TIME_KEY = 1;
    uint256 internal constant FULL = 10 ** 30;

    /// Same run, patched market: the trader's claim no longer reverts, so the run's own
    /// check that the claim reverted fails and nothing is left locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarketUtils market = e.market();
        CollateralToken token = e.token();

        vm.expectRevert(bytes("claim did not revert"));
        e.run();

        // The run was rolled back: nothing credited, nothing stuck.
        assertEq(token.balanceOf(address(market)), 0, "market holds nothing after the rollback");
        assertEq(token.balanceOf(USER), 0, "user untouched by the rolled-back run");

        // The same steps the run performs, on the same patched market: credit the trader
        // 1000 COLL with the full 1e30 factor, then claim for the trader.
        uint256 credited =
            market.creditClaimable(address(market), address(token), TIME_KEY, USER, 1000 ether, market.floatPrecision());
        assertEq(credited, 1000 ether, "market escrows 1000");
        assertEq(market.previewAdjusted(address(market), address(token), TIME_KEY, USER), 1000 ether, "adjusted 1000");
        assertEq(market.previewClaimed(address(market), address(token), TIME_KEY, USER), 0, "claimed starts at 0");

        market.claimCollateral(address(market), address(token), TIME_KEY, USER, USER);

        assertEq(token.balanceOf(USER), 1000 ether, "trader is paid the full 1000");
        assertEq(token.balanceOf(address(market)), 0, "no collateral stuck in the market");
        assertEq(market.previewClaimed(address(market), address(token), TIME_KEY, USER), 1000 ether, "claimed recorded");
        console2.log("patched: trader received", token.balanceOf(USER));
        console2.log("patched: market left", token.balanceOf(address(market)));
    }

    /// The patched guard still does its job: it pays only the unclaimed remainder, follows
    /// a raised claimable factor, and reverts once everything owed has been claimed.
    function test_patched_claimPaysRemainderOnceThenReverts() public {
        DataStore store = new DataStore();
        CollateralToken token = new CollateralToken();
        MarketUtils market = new MarketUtils(store, token);
        address m = address(market);
        address t = address(token);

        // Half the credit is claimable at first (factor 0.5e30).
        market.creditClaimable(m, t, TIME_KEY, USER, 1000 ether, FULL / 2);
        market.claimCollateral(m, t, TIME_KEY, USER, USER);
        assertEq(token.balanceOf(USER), 500 ether, "first claim pays the adjusted 500");
        assertEq(market.previewClaimed(m, t, TIME_KEY, USER), 500 ether, "claimed 500");

        // Nothing new is claimable at the same factor.
        vm.expectRevert(abi.encodeWithSelector(CollateralAlreadyClaimed.selector, 500 ether, 500 ether));
        market.claimCollateral(m, t, TIME_KEY, USER, USER);

        // The factor is raised to the full 1e30: only the 500 remainder is paid.
        store.setUint(Keys.claimableCollateralFactorKey(m, t, TIME_KEY, USER), FULL);
        market.claimCollateral(m, t, TIME_KEY, USER, USER);
        assertEq(token.balanceOf(USER), 1000 ether, "second claim pays the remaining 500");
        assertEq(token.balanceOf(m), 0, "market fully paid out");

        // Fully claimed: a further claim reverts, and so does a claim with no credit at all.
        vm.expectRevert(abi.encodeWithSelector(CollateralAlreadyClaimed.selector, 1000 ether, 1000 ether));
        market.claimCollateral(m, t, TIME_KEY, USER, USER);
        vm.expectRevert(abi.encodeWithSelector(CollateralAlreadyClaimed.selector, 0, 0));
        market.claimCollateral(m, t, TIME_KEY + 1, USER, USER);
    }
}
