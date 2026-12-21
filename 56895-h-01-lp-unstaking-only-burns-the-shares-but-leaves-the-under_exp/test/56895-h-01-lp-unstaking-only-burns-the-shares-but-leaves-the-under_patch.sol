// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CabalVault prices
// stake and unstake against totalUnderlying minus unstaked_pending_amounts.
// Everything else is byte-for-byte the vulnerable file, including CabalVaultFixed,
// LpUser, and Exploit.
import "../patch/src/test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under.sol";

// Patch verification for finding 56895 (LP unstake burns shares but still prices
// them against pending underlying). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56895PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched vault: after B unstakes 50, A's 50 shares unbond 50
    /// instead of 75. The leftover 50 shares stay backed by 50 ULP.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.sharesAfterB(), 100 ether, "shares left are A's 100");
        assertEq(e.underlyingAfterB(), 150 ether, "underlying still includes B's pending 50");
        assertEq(e.pendingAfterB(), 50 ether, "B's 50 is pending");
        assertEq(e.fairAmount(), 50 ether, "A unstakes 50 shares");
        assertEq(e.unbondingSeen(), 50 ether, "patched unbonding is 50");
        assertEq(e.paidToA(), 50 ether, "A is paid 50");
        assertEq(e.leftForRemaining(), 50 ether, "50 left for A's remaining 50 shares");
        assertEq(Mini(address(e.token())).balanceOf(ATTACKER), 50 ether, "attacker received the fair 50");
        assertEq(e.vault().sharesOf(address(e)), 50 ether, "A still holds 50 shares");
        assertEq(e.vault().totalShares(), 50 ether, "50 shares remain");
        assertEq(e.vault().totalUnderlying(), 50 ether, "vault underlying matches remaining shares");

        console2.log("patched unbonding");
        console2.log(e.unbondingSeen());
        console2.log("paid to A");
        console2.log(e.paidToA());
        console2.log("left for remaining");
        console2.log(e.leftForRemaining());
        console2.log("attacker ULP");
        console2.log(Mini(address(e.token())).balanceOf(ATTACKER));
    }

    /// Honest stake and unstake still pay 1:1 when nothing is pending, and a
    /// later stake while an exit is pending still mints fair shares.
    function test_patched_stakeAndUnstakeStillWork() public {
        Mini token = new Mini();
        CabalVault vault = new CabalVault(token);
        LpUser userB = new LpUser();
        address userC = address(0xC0FFEE);

        token.mint(address(userB), 50 ether);
        token.mint(address(this), 100 ether);
        token.approve(address(vault), 100 ether);
        userB.stake(vault, token, 50 ether);
        vault.process_lp_stake(100 ether);

        assertEq(vault.totalShares(), 150 ether, "shares after both stakes");
        assertEq(vault.totalUnderlying(), 150 ether, "underlying after both stakes");
        assertEq(vault.sharesOf(address(this)), 100 ether, "A minted 100");
        assertEq(vault.sharesOf(address(userB)), 50 ether, "B minted 50");

        userB.unstake(vault, 50 ether);
        assertEq(vault.totalShares(), 100 ether, "B's shares burned");
        assertEq(vault.unstaked_pending_amounts(), 50 ether, "B's 50 pending");
        assertEq(vault.pendingOf(address(userB)), 50 ether, "B pending 50");

        token.mint(userC, 50 ether);
        vm.startPrank(userC);
        token.approve(address(vault), 50 ether);
        vault.process_lp_stake(50 ether);
        vm.stopPrank();
        assertEq(vault.sharesOf(userC), 50 ether, "C mints 50 while 50 is pending");
        assertEq(vault.totalShares(), 150 ether, "shares after C stakes");
        assertEq(vault.totalUnderlying(), 200 ether, "underlying includes C and pending B");

        uint256 unbonding = vault.process_lp_unstake(50 ether);
        assertEq(unbonding, 50 ether, "A unbonds 50 of remaining live underlying");
        vault.batch_undelegate_pending_lps(address(this), address(userB));
        assertEq(token.balanceOf(address(this)), 50 ether, "A paid 50");
        assertEq(token.balanceOf(address(userB)), 50 ether, "B paid 50");
        assertEq(token.balanceOf(address(vault)), 100 ether, "C's 50 and A's leftover 50 still in the vault");
        assertEq(vault.totalShares(), 100 ether, "100 shares remain");
        assertEq(vault.sharesOf(address(this)), 50 ether, "A leftover 50");
        assertEq(vault.sharesOf(userC), 50 ether, "C still holds 50");
        assertEq(vault.unstaked_pending_amounts(), 0, "pending cleared");
    }
}
