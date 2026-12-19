// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _updateTreasury subtracts
// fundsAvailable/10 when anyone voted in funding, the change Ajna shipped in
// ajna-grants PR 90. Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/20072-h-04-delegation-rewards-are-not-counted-toward-granting-fund.sol";

// Patch verification for finding 20072 (delegate rewards re-added into treasury).
// The control (the book exceeds the tokens held on the original code) is the PoC's
// own test, test/20072-h-04-delegation-rewards-are-not-counted-toward-granting-fund_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20072PatchTest is Test {
    uint256 internal constant INITIAL = 500_000_000 ether;

    function _fund() internal returns (MockAjna ajna, GrantFund gf) {
        ajna = new MockAjna();
        gf = new GrantFund(address(ajna));
        ajna.mint(address(this), INITIAL);
        ajna.approve(address(gf), INITIAL);
        gf.fundTreasury(INITIAL);
    }

    /// One period, then the next. `vote` claims the 10% delegate reward before the update.
    function _closePeriod(uint256 tokensRequested, bool vote)
        internal
        returns (uint256 booked, uint256 real, uint256 gbc, uint256 reward, uint256 nextGbc)
    {
        (MockAjna ajna, GrantFund gf) = _fund();
        uint24 dist1 = gf.startNewDistributionPeriod();
        gbc = gf.getFundsAvailable(dist1);
        gf.seedFundedSlate(dist1, 1, tokensRequested, address(0xC0FFEE));
        if (vote) {
            Voter voter = new Voter();
            gf.seedVoter(dist1, address(voter), 1e18);
            gf.executeStandard(1);
            reward = voter.claim(gf, dist1);
        } else {
            gf.executeStandard(1);
        }
        uint24 dist2 = gf.startNewDistributionPeriod();
        nextGbc = gf.getFundsAvailable(dist2);
        booked = gf.treasury() + nextGbc;
        real = ajna.balanceOf(address(gf));
    }

    /// Same run, patched GrantFund: the book does not exceed the tokens held, so
    /// Exploit.run reverts on its own over-accounting check and the seed is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        GrantFund gf = exp.gf();
        MockAjna ajna = exp.ajna();
        assertEq(gf.treasury(), INITIAL, "seed book");
        assertEq(ajna.balanceOf(address(gf)), INITIAL, "seed real");

        vm.expectRevert(bytes("treasury must be over-accounted"));
        exp.run();

        assertEq(gf.treasury(), INITIAL, "book rolled back");
        assertEq(ajna.balanceOf(address(gf)), INITIAL, "tokens rolled back");
        assertEq(exp.bookedAfterUpdate(), 0, "no booked total stored");
        assertEq(exp.delegateRewardsPaid(), 0, "no reward total stored");
        emit log_named_uint("book and real after rolled-back run", gf.treasury());
    }

    /// Honest periods: a full grant plus the delegate reward leaves book == held,
    /// an unused proposal budget is returned, and an unpaid delegate slice (no
    /// funding votes) is returned too.
    function test_patched_surplusMatchesHeldAjna() public {
        uint256 gbc = 15_000_000 ether;

        (uint256 booked, uint256 real, uint256 gotGbc, uint256 reward, uint256 nextGbc) =
            _closePeriod(gbc * 9 / 10, true);
        assertEq(gotGbc, gbc, "GBC = 3% of 500M");
        assertEq(reward, 1_500_000 ether, "delegate reward = 10% of GBC");
        assertEq(real, 485_000_000 ether, "500M - 15M held");
        assertEq(booked, real, "full grant: 1.5M not re-added");
        assertEq(nextGbc, 14_550_000 ether, "next GBC is 3% of 485M");
        emit log_named_uint("full grant booked", booked);
        emit log_named_uint("full grant held", real);

        (booked, real, gotGbc, reward, nextGbc) = _closePeriod(10_000_000 ether, true);
        assertEq(gotGbc, gbc, "same first GBC");
        assertEq(reward, 1_500_000 ether, "delegate reward unchanged");
        assertEq(real, 488_500_000 ether, "500M - 10M grant - 1.5M reward");
        assertEq(booked, real, "unused 3.5M proposal budget returned");
        emit log_named_uint("partial grant booked", booked);

        (booked, real, gotGbc, reward, nextGbc) = _closePeriod(gbc * 9 / 10, false);
        assertEq(gotGbc, gbc, "same first GBC");
        assertEq(reward, 0, "no funding vote, nothing claimed");
        assertEq(real, 486_500_000 ether, "only the 13.5M grant left");
        assertEq(booked, real, "unpaid 1.5M delegate slice returned");
        emit log_named_uint("no-vote booked", booked);
    }
}
