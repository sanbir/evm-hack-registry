// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PTokenModule.deposit locks
// MINIMUM_DEAD_SHARES (1000) in totalSupply on the first mint and requires every deposit
// to mint a positive pToken amount, the fix Pike shipped (pike-local-markets 8eec330).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep.sol";

// Patch verification for finding 62693 (inflation attack in PTokenModule.deposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep_exp.sol.
//
// Run: forge test --offline -vv
contract Finding62693PatchTest is Test {
    uint256 constant VICTIM_AMT = 5_000e18;

    /// Same Exploit, same run(): the 1-wei opening deposit cannot pay for the 1000 dead
    /// shares, so it underflows and the whole attack reverts. Nobody loses anything.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Underlying token = e.token();
        PTokenModule pToken = e.pToken();
        address victim = address(e.victim());

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(token.balanceOf(victim), VICTIM_AMT, "victim keeps 5000");
        assertEq(token.balanceOf(address(e)), VICTIM_AMT + 1, "attacker keeps only its own 5000 + 1 wei");
        assertEq(pToken.getCash(), 0, "module holds nothing");
        assertEq(pToken.totalSupply(), 0, "no pTokens minted");
        assertEq(pToken.balanceOf(address(e)), 0, "attacker has no pTokens");
    }

    /// The attack adapted to the fix: open with 1001 wei (1 pToken + 1000 dead shares) and
    /// donate 5000. A small deposit that would round to 0 now reverts and the depositor keeps
    /// it; a 5000 deposit mints a positive amount and the attacker loses most of the donation.
    function test_patched_adaptedAttackLosesDonation() public {
        Underlying token = new Underlying();
        PTokenModule pToken = new PTokenModule(token);
        PikeVictim victim = new PikeVictim(token, pToken);
        token.mint(address(this), 1001 + VICTIM_AMT);
        token.mint(address(victim), VICTIM_AMT + 1e18);
        token.approve(address(pToken), type(uint256).max);

        assertEq(pToken.deposit(1001), 1, "attacker gets 1 pToken");
        assertEq(pToken.totalSupply(), 1001, "1000 dead shares + 1");
        token.transfer(address(pToken), VICTIM_AMT);

        // 1e18 at the inflated rate would mint 0: rejected, the victim keeps the tokens.
        vm.expectRevert(bytes("zero pTokens"));
        victim.deposit(1e18);
        assertEq(token.balanceOf(address(victim)), VICTIM_AMT + 1e18, "victim keeps the 1e18");

        victim.deposit(VICTIM_AMT);
        uint256 victimShares = pToken.balanceOf(address(victim));
        assertGt(victimShares, 0, "victim minted a positive amount");
        emit log_named_uint("victim pTokens for 5000", victimShares);

        uint256 out = pToken.redeem(1);
        emit log_named_uint("attacker redeems 1 pToken for", out);
        uint256 spent = 1001 + VICTIM_AMT;
        assertLt(out, spent / 100, "attacker recovers under 1% of what it put in");
        assertEq(token.balanceOf(address(this)), out, "no profit");
    }

    /// Honest flow: the first depositor gets amount - 1000, later depositors get a
    /// proportional amount, and redeem pays out pro rata.
    function test_patched_depositAndRedeemStillWork() public {
        Underlying token = new Underlying();
        PTokenModule pToken = new PTokenModule(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 1e18);
        token.mint(bob, 2e18);

        vm.startPrank(alice);
        token.approve(address(pToken), type(uint256).max);
        assertEq(pToken.deposit(1e18), 1e18 - 1000, "first depositor: amount - dead shares");
        vm.stopPrank();
        assertEq(pToken.totalSupply(), 1e18, "supply includes the dead shares");
        assertEq(pToken.exchangeRate(), 1e18, "rate 1:1");

        vm.startPrank(bob);
        token.approve(address(pToken), type(uint256).max);
        assertEq(pToken.deposit(2e18), 2e18, "second depositor at 1:1");
        assertEq(pToken.redeem(2e18), 2e18, "bob redeems in full");
        vm.stopPrank();

        vm.prank(alice);
        assertEq(pToken.redeem(1e18 - 1000), 1e18 - 1000, "alice redeems all but the dead shares");
        assertEq(pToken.totalSupply(), 1000, "only dead shares remain");
        assertEq(pToken.getCash(), 1000, "1000 wei stay behind them");
    }
}
