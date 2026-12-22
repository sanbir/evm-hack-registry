// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SelfPeggingAsset.mint locks
// NUMBER_OF_DEAD_SHARES (1000) at address(0) on the first mint and gives the first minter
// amount - 1000 shares, the fix NUTS Finance shipped in tapio-eth commit 906ed86.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/62659-initial-mint-front-run-inflation-attack-mixbytes-none-nuts-f.sol";

// Patch verification for finding 62659 (initial mint front-run inflation attack).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62659-initial-mint-front-run-inflation-attack-mixbytes-none-nuts-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract InitialMintInflationPatchTest is Test {
    uint256 constant VICTIM_AMT = 1_000e18;

    /// Same attack, patched pool: the 1 wei first mint cannot pay for the 1000 dead
    /// shares, so `amount - NUMBER_OF_DEAD_SHARES` underflows and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SpaToken token = e.token();
        SelfPeggingAsset pool = e.pool();
        address victim = address(e.victim());
        uint256 attackerStart = token.balanceOf(address(e));

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(token.balanceOf(victim), VICTIM_AMT, "victim keeps 1000");
        assertEq(pool.sharesOf(victim), 0, "victim never minted");
        assertEq(token.balanceOf(address(e)), attackerStart, "attacker gains nothing");
        assertEq(attackerStart, VICTIM_AMT + 1, "attacker still holds 1000 + 1 wei");
        assertEq(token.balanceOf(address(pool)), 0, "pool untouched");
        assertEq(pool.totalShares(), 0, "no shares exist");
    }

    /// The same attack with the smallest seed that does get 1 share (1001 wei): the
    /// victim's mint now gets a nonzero share count, and the attacker loses almost the
    /// whole donation to the dead shares.
    function test_patched_largerSeedLosesMoney() public {
        SpaToken token = new SpaToken();
        SelfPeggingAsset pool = new SelfPeggingAsset(token);
        SpaVictim victim = new SpaVictim(token, pool);
        uint256 seed = pool.NUMBER_OF_DEAD_SHARES() + 1;
        token.mint(address(this), seed + VICTIM_AMT);
        token.mint(address(victim), VICTIM_AMT);
        uint256 attackerStart = token.balanceOf(address(this));

        token.approve(address(pool), type(uint256).max);
        assertEq(pool.mint(seed, 0), 1, "attacker holds 1 share");
        assertEq(pool.sharesOf(address(0)), 1000, "1000 dead shares");
        token.transfer(address(pool), VICTIM_AMT);
        victim.mint(VICTIM_AMT);

        uint256 victimShares = pool.sharesOf(address(victim));
        assertGt(victimShares, 0, "victim gets shares");
        uint256 out = pool.redeem(1);
        uint256 attackerEnd = token.balanceOf(address(this));
        emit log_named_uint("victim shares", victimShares);
        emit log_named_decimal_uint("attacker redeems", out, 18);
        emit log_named_decimal_uint("attacker loss", attackerStart - attackerEnd, 18);
        assertLt(attackerEnd, attackerStart, "attack costs the attacker");
        assertGt(attackerStart - attackerEnd, 990e18, "attacker loses > 990 of the 1000 donation");
    }

    /// Honest flow: a first deposit of 1000 gets 1000e18 - 1000 shares, a second deposit
    /// gets shares by the model's unchanged pricing rule, and both redeem; every token except
    /// the 1000-share dead stake comes back out.
    function test_patched_mintAndRedeemStillWork() public {
        SpaToken token = new SpaToken();
        SelfPeggingAsset pool = new SelfPeggingAsset(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, VICTIM_AMT);
        token.mint(bob, 500e18);

        vm.startPrank(alice);
        token.approve(address(pool), type(uint256).max);
        assertEq(pool.mint(VICTIM_AMT, VICTIM_AMT), VICTIM_AMT - 1000, "first mint minus dead shares");
        vm.stopPrank();
        assertEq(pool.totalShares(), VICTIM_AMT, "total shares = first deposit");
        assertEq(pool.sharesOf(address(0)), 1000, "dead shares at address(0)");

        vm.startPrank(bob);
        token.approve(address(pool), type(uint256).max);
        uint256 bobShares = pool.mint(500e18, 500e18);
        vm.stopPrank();
        // Same rule as the original model: amount * supply / balance after the transfer in.
        assertEq(bobShares, uint256(500e18) * VICTIM_AMT / 1_500e18, "second mint priced as before");
        assertGt(bobShares, 0, "second mint gets shares");

        uint256 total = pool.totalShares();
        vm.prank(alice);
        uint256 aliceOut = pool.redeem(VICTIM_AMT - 1000);
        assertEq(aliceOut, (VICTIM_AMT - 1000) * 1_500e18 / total, "alice gets her pro-rata part");
        vm.prank(bob);
        uint256 bobOut = pool.redeem(bobShares);
        assertGt(bobOut, 0, "bob redeems");
        assertEq(pool.totalShares(), 1000, "only the dead shares remain");
        assertEq(aliceOut + bobOut + token.balanceOf(address(pool)), 1_500e18, "every token accounted for");
        emit log_named_decimal_uint("dead-share residual", token.balanceOf(address(pool)), 18);
        assertLt(token.balanceOf(address(pool)), 1e6, "dead stake keeps only dust");
    }
}
