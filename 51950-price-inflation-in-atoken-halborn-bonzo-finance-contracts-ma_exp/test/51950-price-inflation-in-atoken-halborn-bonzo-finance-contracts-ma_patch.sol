// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AToken.deposit() locks
// MINIMUM_LIQUIDITY (1000) shares at address(0) on the first deposit and refuses a
// mint of 0 shares, the two AToken-level checks Halborn recommended. Everything
// else is byte-for-byte the vulnerable file, including ATokenFixed, the Exploit
// and the attack it runs.
import "../patch/src/test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma.sol";

// Patch verification for finding 51950 (AToken first-deposit share inflation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp.sol.
//
// Run offline: cd 51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp && forge test --offline -vv
contract ATokenInflationPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched AToken: the 1 wei first deposit cannot pay for the
    /// 1000 locked shares, so deposit() reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();

        vm.expectRevert(bytes("INSUFFICIENT_FIRST_DEPOSIT"));
        exp.run();

        // run() deploys the token, vault and victim, so a revert unwinds those
        // too. Replay the same opening on a patched vault the test owns, and
        // assert the victim still holds the 10 ether the original run took.
        ERC20Mini token = new ERC20Mini("UNDERLYING");
        AToken vault = new AToken(token);
        Depositor victim = new Depositor();

        token.mint(address(this), 1 + 10 ether);
        token.approve(address(vault), 1);
        vm.expectRevert(bytes("INSUFFICIENT_FIRST_DEPOSIT"));
        vault.deposit(1);

        token.mint(address(victim), 10 ether);
        assertEq(token.balanceOf(address(victim)), 10 ether, "victim keeps 10 ether");
        assertEq(vault.balanceOf(address(victim)), 0, "victim has no shares");
        assertEq(vault.totalSupply(), 0, "no 1 wei share was minted");
        assertEq(token.balanceOf(address(vault)), 0, "pool stays empty");
        assertEq(token.balanceOf(SINK), 0, "nothing moved to the sink");
        assertEq(exp.profit(), 0, "exploit recorded no profit");
    }

    /// Honest deposits and withdrawals still work. The first deposit mints
    /// amount - 1000, a later deposit mints proportional shares, both sides
    /// withdraw, and a deposit that would mint 0 shares reverts.
    function test_patched_depositsAndWithdrawalsStillWork() public {
        ERC20Mini token = new ERC20Mini("UNDERLYING");
        AToken vault = new AToken(token);
        address bob = address(0xB0B);
        address carol = address(0xCA401);

        token.mint(bob, 100 ether);
        token.mint(carol, 50 ether);

        vm.startPrank(bob);
        token.approve(address(vault), type(uint256).max);
        uint256 bobShares = vault.deposit(100 ether);
        vm.stopPrank();
        assertEq(bobShares, 100 ether - 1000, "first deposit: amount - MINIMUM_LIQUIDITY");
        assertEq(vault.totalSupply(), 100 ether, "total supply includes the locked shares");
        assertEq(vault.balanceOf(address(0)), 1000, "1000 shares locked at address(0)");

        vm.startPrank(carol);
        token.approve(address(vault), type(uint256).max);
        uint256 carolShares = vault.deposit(50 ether);
        vm.stopPrank();
        assertEq(carolShares, 50 ether, "second deposit: proportional shares");

        vm.prank(carol);
        assertEq(vault.withdraw(carolShares), 50 ether, "carol withdraws her deposit");
        vm.prank(bob);
        assertEq(vault.withdraw(bobShares), 100 ether - 1000, "bob withdraws all but the locked 1000 wei");
        assertEq(token.balanceOf(address(vault)), 1000, "only the locked 1000 wei stays in the pool");

        // A deposit that would mint 0 shares now reverts and keeps the depositor's tokens.
        AToken v2 = new AToken(token);
        token.mint(carol, 2000 + 1 ether + 1);
        vm.startPrank(carol);
        token.approve(address(v2), type(uint256).max);
        v2.deposit(2000); // 1000 shares to carol, 1000 locked
        token.transfer(address(v2), 1 ether); // inflate the share price
        uint256 carolBal = token.balanceOf(carol);
        vm.expectRevert(bytes("zero shares minted"));
        v2.deposit(1);
        vm.stopPrank();
        assertEq(token.balanceOf(carol), carolBal, "rounded-to-zero deposit refused, tokens kept");
    }
}
