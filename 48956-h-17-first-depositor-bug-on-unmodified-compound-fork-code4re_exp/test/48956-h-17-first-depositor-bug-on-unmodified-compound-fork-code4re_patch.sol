// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CToken.mint locks 1000 dead
// shares to address(0) on the first mint and takes them out of the first minter's shares,
// the fix recommended in the Code4rena report (Uniswap V2's MINIMUM_LIQUIDITY). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.sol";

// Patch verification for finding 48956 (Rubicon H-17, first-depositor inflation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48956PatchTest is Test {
    /// Same attack, patched CToken: Alice's 1-share first mint cannot pay for the 1000
    /// dead shares, so it underflows and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        CToken cToken = e.cToken();
        address alice = address(e.alice());
        address bob = address(e.bob());

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing moved: Bob keeps his 100e18, Alice has no shares and no extra tokens.
        assertEq(token.balanceOf(bob), 100e18, "bob keeps his deposit money");
        assertEq(token.balanceOf(alice), 200e18, "alice gains nothing");
        assertEq(cToken.balanceOf(bob), 0, "bob never deposited");
        assertEq(cToken.balanceOf(alice), 0, "alice has no shares");
        assertEq(cToken.totalSupply(), 0, "market still empty");
        assertEq(cToken.getCash(), 0, "no cash in the market");
    }

    /// The attack adapted to the fix: Alice mints just enough to cover the dead shares
    /// (1001 shares, 1 of them hers), donates 100e18 and waits for Bob. Bob now gets
    /// shares, and Alice's redemption returns only a sliver of her donation: the
    /// dead shares own almost all of it.
    function test_patched_largerFirstMintDoesNotPay() public {
        MockERC20 token = new MockERC20("TEST", "TEST");
        CToken cToken = new CToken(token);
        Actor alice = new Actor(cToken, token);
        Actor bob = new Actor(cToken, token);
        token.mint(address(alice), 200e18);
        token.mint(address(bob), 100e18);

        alice.doMint(1001 * 2e8); // 1001 shares at the initial 2e26 rate: 1000 dead + 1 for Alice
        assertEq(cToken.balanceOf(address(alice)), 1, "alice holds 1 share");
        assertEq(cToken.balanceOf(address(0)), 1000, "1000 dead shares");
        assertEq(cToken.totalSupply(), 1001, "supply 1001");

        alice.doDonate(100e18);
        bob.doMint(100e18);
        uint256 bobShares = cToken.balanceOf(address(bob));
        assertGt(bobShares, 0, "bob is no longer rounded to 0 shares");
        emit log_named_uint("bob shares", bobShares);

        alice.doRedeem(1);
        uint256 aliceEnd = token.balanceOf(address(alice));
        emit log_named_decimal_uint("alice end balance", aliceEnd, 18);
        assertLt(aliceEnd, 101e18, "alice loses almost all of her 100e18 donation");

        bob.doRedeem(bobShares);
        uint256 bobEnd = token.balanceOf(address(bob));
        emit log_named_decimal_uint("bob end balance", bobEnd, 18);
        assertGt(bobEnd, 99.9e18, "bob gets back at least 99.9% of his deposit");
    }

    /// Honest use still works: the first depositor pays only the 1000 dead shares, a
    /// second depositor mints at the fair rate, and both redeem what they put in.
    function test_patched_honestDepositsAndRedeemsStillWork() public {
        MockERC20 token = new MockERC20("TEST", "TEST");
        CToken cToken = new CToken(token);
        Actor alice = new Actor(cToken, token);
        Actor bob = new Actor(cToken, token);
        token.mint(address(alice), 10e18);
        token.mint(address(bob), 10e18);

        alice.doMint(10e18); // 10e18 * 1e18 / 2e26 = 5e10 shares, 1000 of them locked
        assertEq(cToken.balanceOf(address(alice)), 5e10 - 1000, "alice shares");
        assertEq(cToken.totalSupply(), 5e10, "supply");
        assertEq(cToken.exchangeRateStored(), 2e26, "rate unchanged by the floor");

        bob.doMint(10e18);
        assertEq(cToken.balanceOf(address(bob)), 5e10, "bob mints at the fair rate");
        assertEq(cToken.totalSupply(), 1e11, "supply");

        bob.doRedeem(5e10);
        assertEq(token.balanceOf(address(bob)), 10e18, "bob gets his 10e18 back");

        alice.doRedeem(5e10 - 1000);
        // Alice paid 1000 shares at 2e26 = 2e11 wei (0.0000002 TEST) for the floor.
        assertEq(token.balanceOf(address(alice)), 10e18 - 2e11, "alice gets 10e18 minus the floor");
        assertEq(cToken.getCash(), 2e11, "the floor's cash stays locked");
        assertEq(cToken.totalSupply(), 1000, "only dead shares remain");
    }
}
