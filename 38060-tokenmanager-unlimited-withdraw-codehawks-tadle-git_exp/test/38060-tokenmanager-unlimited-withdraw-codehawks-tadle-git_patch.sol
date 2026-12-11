// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenManager.withdraw writes
// userTokenBalanceMap[msg.sender][token][type] back to 0 right after reading it and before
// the transfer, the Codehawks recommendation. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38060-tokenmanager-unlimited-withdraw-codehawks-tadle-git.sol";

// Patch verification for finding 38060 (Tadle TokenManager.withdraw never clears the claim).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38060-tokenmanager-unlimited-withdraw-codehawks-tadle-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract TokenManagerWithdrawPatchTest is Test {
    /// Same attack, patched TokenManager: the 100 USDC credit pays once, the other nine
    /// withdraws find a zero claim, so the run's own `require(... == 1000 ether, "drained")`
    /// reverts and everything is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC token = e.token();
        CapitalPool pool = e.pool();
        TokenManager manager = e.manager();

        vm.expectRevert(bytes("drained"));
        e.run();
        assertEq(token.balanceOf(address(e)), 0, "exploit got nothing");
        assertEq(token.balanceOf(address(pool)), 0, "run fully rolled back");

        // The same steps, one by one, on the same contracts, without the run's final checks:
        // the pool holds 1000, the attacker has a 100 credit and calls withdraw ten times.
        token.mint(address(pool), 1000 ether);
        pool.approveToken(token, address(manager));
        manager.creditRefund(address(this), address(token), 100 ether);
        for (uint256 i = 0; i < 10; i++) {
            manager.withdraw(address(token), 0);
        }
        assertEq(token.balanceOf(address(this)), 100 ether, "attacker gets only its 100 credit");
        assertEq(token.balanceOf(address(pool)), 900 ether, "other makers' 900 stay in the pool");
        assertEq(manager.userTokenBalanceMap(address(this), address(token), 0), 0, "credit consumed");
    }

    /// Honest users still withdraw exactly what they were credited, credits added later are
    /// paid again, and one user's withdrawal leaves other users and other balance types alone.
    function test_patched_withdrawPaysEachCreditOnce() public {
        MockUSDC token = new MockUSDC();
        CapitalPool pool = new CapitalPool();
        TokenManager manager = new TokenManager(pool);
        token.mint(address(pool), 1000 ether);
        pool.approveToken(token, address(manager));

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        manager.creditRefund(alice, address(token), 100 ether);
        manager.creditRefund(bob, address(token), 250 ether);

        vm.prank(alice);
        manager.withdraw(address(token), 0);
        assertEq(token.balanceOf(alice), 100 ether, "alice paid her credit");
        assertEq(manager.userTokenBalanceMap(alice, address(token), 0), 0, "alice credit cleared");
        assertEq(manager.userTokenBalanceMap(bob, address(token), 0), 250 ether, "bob credit untouched");

        // A second withdraw with nothing credited is a no-op.
        vm.prank(alice);
        manager.withdraw(address(token), 0);
        assertEq(token.balanceOf(alice), 100 ether, "no double pay");

        // A later credit is paid again.
        manager.creditRefund(alice, address(token), 40 ether);
        vm.prank(alice);
        manager.withdraw(address(token), 0);
        assertEq(token.balanceOf(alice), 140 ether, "new credit paid");

        // Withdrawing another balance type with no credit leaves the refund credit intact.
        vm.prank(bob);
        manager.withdraw(address(token), 1);
        assertEq(manager.userTokenBalanceMap(bob, address(token), 0), 250 ether, "type 0 untouched");
        vm.prank(bob);
        manager.withdraw(address(token), 0);
        assertEq(token.balanceOf(bob), 250 ether, "bob paid his credit");

        assertEq(token.balanceOf(address(pool)), 1000 ether - 390 ether, "pool paid exactly the credits");
    }
}
