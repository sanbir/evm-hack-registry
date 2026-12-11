// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RToken.mint passes
// amountScaled = amountToMint.rayDiv(index_) to _mint instead of the underlying
// amountToMint, as Aave's ScaledBalanceTokenBase._mintScaled does. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57138-wrong-amount-is-minted-to-user-when-they-deposit-into-the-le.sol";

// Patch verification for finding 57138 (RToken.mint credits the underlying amount).
// The control (the attacker withdraws 1100 for a 1000 deposit on the original code) is
// the PoC's own test,
// test/57138-wrong-amount-is-minted-to-user-when-they-deposit-into-the-le_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57138PatchTest is Test {
    uint256 internal constant NEW_INDEX = 11 * 10 ** 26;

    /// Same run, patched RToken: the 1000 deposit at index 1.1e27 is credited as
    /// 909.09 scaled shares, so the exploit's check that it got 1000 raw shares fails
    /// and the run is rolled back. Replaying the same steps by hand, the deposit
    /// withdraws 1000 minus 1 wei and Alice's 1000 stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        RToken rt = e.rtoken();
        Victim alice = e.victim();

        vm.expectRevert(bytes("raw mint"));
        e.run();

        // Rolled back: nobody was paid, Alice still holds her 1000.
        assertEq(e.withdrawn(), 0, "nothing withdrawn");
        assertEq(token.balanceOf(address(e)), 1000 ether, "attacker still has only its 1000");
        assertEq(token.balanceOf(address(alice)), 1000 ether, "alice's 1000 untouched");
        assertEq(token.balanceOf(address(rt)), 0, "pool empty");

        // The same steps, driven from this test as the depositor.
        alice.seed(rt, token);
        assertEq(rt.balanceOf(address(alice)), 1000 ether, "alice 1000 shares at 1e27");
        rt.accrueTo(NEW_INDEX);
        token.mint(address(this), 1000 ether);
        token.approve(address(rt), 1000 ether);
        rt.deposit(1000 ether);

        uint256 shares = rt.balanceOf(address(this));
        assertEq(shares, uint256(1000 ether) * 1e27 / NEW_INDEX, "scaled shares minted");
        assertLt(shares, 1000 ether, "not the raw 1000");

        uint256 got = rt.withdraw();
        assertEq(got, 1000 ether - 1, "deposit back, rounding dust only");
        assertEq(token.balanceOf(address(this)), 1000 ether - 1, "no profit");
        assertEq(token.balanceOf(address(rt)), 1000 ether + 1, "alice's 1000 still in the pool");
        console2.log("patched deposit shares");
        console2.log(shares);
        console2.log("patched withdraw");
        console2.log(got);
    }

    /// Honest flow on the patched RToken: deposits at two different indexes are each
    /// credited the scaled share, and once the interest behind the index is in the pool
    /// both depositors withdraw exactly what they are owed.
    function test_patched_depositsAtDifferentIndexesWithdrawFairly() public {
        Token token = new Token();
        RToken rt = new RToken(token);
        address bob = address(0xB0B);
        address carol = address(0xCA201);

        // Bob deposits 1000 at index 1e27: 1000 shares.
        token.mint(bob, 1000 ether);
        vm.startPrank(bob);
        token.approve(address(rt), 1000 ether);
        rt.deposit(1000 ether);
        vm.stopPrank();
        assertEq(rt.balanceOf(bob), 1000 ether, "bob shares at 1e27");
        assertEq(rt.userIndex(bob), 1e27, "bob index");

        // Interest: the index moves to 1.1e27 and the 100 it represents is paid in.
        rt.accrueTo(NEW_INDEX);
        token.mint(address(rt), 100 ether);
        assertEq(rt.preview(bob), 1100 ether, "bob earned 100");

        // Carol deposits 1100 at index 1.1e27: 1000 shares, worth exactly 1100.
        token.mint(carol, 1100 ether);
        vm.startPrank(carol);
        token.approve(address(rt), 1100 ether);
        rt.deposit(1100 ether);
        vm.stopPrank();
        assertEq(rt.balanceOf(carol), 1000 ether, "carol 1000 scaled shares");
        assertEq(rt.preview(carol), 1100 ether, "worth her deposit, no unearned interest");
        assertEq(rt.totalSupply(), 2000 ether, "total scaled supply");

        vm.prank(carol);
        assertEq(rt.withdraw(), 1100 ether, "carol gets her 1100 back");
        vm.prank(bob);
        assertEq(rt.withdraw(), 1100 ether, "bob gets principal plus interest");
        assertEq(token.balanceOf(address(rt)), 0, "pool settles exactly");
        assertEq(rt.totalSupply(), 0, "no shares left");
    }
}
