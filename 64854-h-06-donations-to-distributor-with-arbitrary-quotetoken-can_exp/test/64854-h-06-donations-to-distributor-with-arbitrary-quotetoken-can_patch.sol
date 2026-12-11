// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Distributor.addRewards
// rejects a quote token that is not the pool's registered quoteAsset, as the
// Code4rena H-06 recommendation asks ("validate both the launch asset and quote
// asset"). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.sol";

// Patch verification for finding 64854 (GTE Distributor.addRewards accepts an arbitrary quote token).
// The control (the attack drains real quote on the original code) is the PoC's own test,
// test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract DistributorFakeQuotePatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    /// Same attack, patched Distributor: the fake-token donation reverts, so no quote
    /// rewards are booked and no real quote can be claimed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Distributor dist = e.dist();
        MockERC20 realQuote = e.realQuote();

        vm.expectRevert(bytes("InvalidQuoteAsset"));
        e.run();

        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(realQuote.balanceOf(address(e)), 0, "attacker holds no real quote");
        assertEq(dist.pendingQuoteRewards(), 0, "no rewards booked");
        assertEq(dist.accQuoteRewardPerShare(), 0, "reward index untouched");

        // The same steps one by one, with the honest 10_000 quote already in the pool:
        // the fake donation is rejected and the attacker's claim pays nothing.
        MockERC20 launch = e.launch();
        FakeQuote fake = e.fake();
        realQuote.mint(address(dist), 10_000e18);
        dist.increaseStake(address(this), 100);
        dist.increaseStake(ALICE, 100);

        vm.expectRevert(bytes("InvalidQuoteAsset"));
        dist.addRewards(address(launch), address(fake), 0, 10_000e18);
        // Token order does not help: the fake on the token0 side is rejected too.
        vm.expectRevert(bytes("InvalidQuoteAsset"));
        dist.addRewards(address(fake), address(launch), 10_000e18, 0);

        (, uint256 quoteOut) = dist.claimRewards(address(launch));
        assertEq(quoteOut, 0, "attacker claims nothing");
        assertEq(realQuote.balanceOf(address(this)), 0, "no real quote paid");
        assertEq(realQuote.balanceOf(address(dist)), 10_000e18, "distributor keeps the honest 10_000");
        console2.log("distributor real quote after blocked attack", realQuote.balanceOf(address(dist)));
    }

    /// Honest donations in the registered quote token still work in either token order
    /// and are paid out pro rata to the stakers.
    function test_patched_realQuoteRewardsStillDistributed() public {
        MockERC20 launch = new MockERC20("Launch", "LNCH");
        MockERC20 quote = new MockERC20("USDC", "USDC");
        Distributor dist = new Distributor();
        dist.createRewardsPair(address(launch), address(quote));

        dist.increaseStake(ALICE, 100);
        dist.increaseStake(BOB, 300);

        quote.mint(address(this), 8_000e18);
        quote.approve(address(dist), type(uint256).max);
        dist.addRewards(address(launch), address(quote), 0, 4_000e18); // launch, quote order
        dist.addRewards(address(quote), address(launch), 4_000e18, 0); // quote, launch order
        assertEq(quote.balanceOf(address(dist)), 8_000e18, "both donations pulled");
        assertEq(dist.totalPending(address(quote)), 8_000e18, "pending booked on the real quote");

        vm.prank(ALICE);
        (, uint256 aliceOut) = dist.claimRewards(address(launch));
        vm.prank(BOB);
        (, uint256 bobOut) = dist.claimRewards(address(launch));

        assertEq(aliceOut, 2_000e18, "alice 100/400 of 8000");
        assertEq(bobOut, 6_000e18, "bob 300/400 of 8000");
        assertEq(quote.balanceOf(ALICE), 2_000e18, "alice paid");
        assertEq(quote.balanceOf(BOB), 6_000e18, "bob paid");
        assertEq(quote.balanceOf(address(dist)), 0, "fully distributed");
    }
}
