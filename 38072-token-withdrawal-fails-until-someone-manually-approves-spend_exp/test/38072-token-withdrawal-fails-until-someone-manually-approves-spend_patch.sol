// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenManager.withdraw checks
// TokenManager's allowance on the capital pool and, when it is 0, calls
// capitalPool.approve(token) before pulling the refund, as the audit recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/38072-token-withdrawal-fails-until-someone-manually-approves-spend.sol";

// Patch verification for finding 38072 (Tadle TokenManager.withdraw pulls from the
// capital pool with no allowance). The control (the refund is stuck on the original
// code) is the PoC's own test,
// test/38072-token-withdrawal-fails-until-someone-manually-approves-spend_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38072PatchTest is Test {
    uint256 internal constant REFUND = 1_200_000 ether;

    /// Same run, patched TokenManager: the maker's withdraw succeeds, so the exploit's
    /// check that the refund is stuck fails and the run reverts with "not stuck".
    /// Replaying the same steps outside the run shows the maker is paid in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20Mini token = e.token();
        CapitalPool pool = e.pool();
        TokenManager manager = e.manager();
        Maker maker = e.maker();
        assertEq(token.allowance(address(pool), address(manager)), 0, "setup: no allowance");

        vm.expectRevert(bytes("not stuck"));
        e.run();

        // Same steps as run(): credit the maker refund, allowance 0, maker withdraws.
        manager.addTokenBalance(address(maker), address(token), 4, REFUND);
        assertEq(token.allowance(address(pool), address(manager)), 0, "allowance still 0");
        assertTrue(maker.tryWithdraw(manager, address(token)), "withdraw succeeds");

        assertEq(token.balanceOf(address(maker)), REFUND, "maker paid the full refund");
        assertEq(token.balanceOf(address(pool)), 0, "nothing left stuck in the pool");
        assertEq(manager.userTokenBalanceMap(address(maker), address(token), 4), 0, "claimable cleared");
        assertEq(token.allowance(address(pool), address(manager)), type(uint256).max, "pool approved TokenManager");
    }

    /// Honest flows still work: two makers withdraw in turn (the second reuses the
    /// approval), a repeat withdraw pays nothing, and a maker with no balance gets nothing.
    function test_patched_withdrawPaysEachMakerOnce() public {
        ERC20Mini token = new ERC20Mini();
        CapitalPool pool = new CapitalPool();
        TokenManager tm = new TokenManager(token, address(pool));
        Maker a = new Maker();
        Maker b = new Maker();
        token.mint(address(pool), 300 ether);
        tm.addTokenBalance(address(a), address(token), 4, 100 ether);
        tm.addTokenBalance(address(b), address(token), 4, 200 ether);

        assertTrue(a.tryWithdraw(tm, address(token)), "maker A");
        assertEq(token.balanceOf(address(a)), 100 ether, "A paid");
        assertEq(token.allowance(address(pool), address(tm)), type(uint256).max, "approved once, max");

        assertTrue(b.tryWithdraw(tm, address(token)), "maker B");
        assertEq(token.balanceOf(address(b)), 200 ether, "B paid");
        assertEq(token.balanceOf(address(pool)), 0, "pool paid out exactly the credited refunds");

        // A second withdraw finds 0 claimable and returns without moving tokens.
        assertTrue(a.tryWithdraw(tm, address(token)), "repeat withdraw is a no-op");
        assertEq(token.balanceOf(address(a)), 100 ether, "no double payment");

        // A maker with no balance cannot pull anything either.
        Maker c = new Maker();
        assertTrue(c.tryWithdraw(tm, address(token)), "zero balance returns");
        assertEq(token.balanceOf(address(c)), 0, "nothing paid");
    }
}
