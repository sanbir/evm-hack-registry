// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YieldVault gets one
// nonReentrant lock (reusing its unused `_inRedeem` slot) on both redeemNative() and
// processWithdrawRequest(), the vault-side counterpart of AbstractYieldStrategy's
// initiateWithdraw(). This mirrors Notional's fix (notional-v4 PR #34, commit abcd6be):
// redeemNative() was already nonReentrant there and the fix added the same guard to
// initiateWithdraw(). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system.sol";

// Patch verification for finding 63524 (redeemNative reentrancy double-subtracts
// s_yieldTokenBalance). The control (the attack succeeds on the original code) is the
// PoC's own test, test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system_exp.sol.
//
// Run offline: forge test --offline -vv
contract NotionalRedeemReentrancyPatchTest is Test {
    /// Same attack, patched vault: the reentrant withdraw reverts with REENTRANCY, which
    /// unwinds the whole redeem, so no yield tokens end up unaccounted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        YieldVault vault = exploit.vault();
        MockERC20 yieldToken = exploit.yieldToken();

        vm.expectRevert(bytes("REENTRANCY"));
        exploit.run();

        // Nothing was redeemed, withdrawn or frozen: accounting equals the real balance.
        assertEq(vault.s_yieldTokenBalance(), yieldToken.balanceOf(address(vault)), "accounting == balance");
        assertEq(exploit.frozen(), 0, "no yield tokens frozen");
        assertEq(yieldToken.balanceOf(address(exploit)), 0, "no withdraw paid out");
        assertEq(yieldToken.balanceOf(address(0xDEAD)), 0, "no trade executed");
    }

    /// The attack's steps rebuilt outside Exploit.run() (whose own checks need an empty vault),
    /// against a vault that already holds 20 yield tokens: the reentrant withdraw reverts the
    /// redeem, so balance, accounting and shares are all left exactly as they were.
    function test_patched_reentrantRedeemCannotFreezeYield() public {
        MockERC20 yieldToken = new MockERC20("weETH", "weETH");
        MockERC20 asset = new MockERC20("WETH", "WETH");
        MaliciousToken mal = new MaliciousToken();
        LendingRouter router = new LendingRouter();
        YieldVault vault = new YieldVault(yieldToken, asset);
        vault.setRouter(address(router));
        vault.setTradeTarget(address(mal));
        mal.configure(address(router), address(this), address(vault));
        mal.mint(address(vault), 1000 ether);

        yieldToken.mint(address(this), 20 ether);
        yieldToken.approve(address(vault), type(uint256).max);
        vault.seed(address(this), 20 ether, 20 ether);

        vm.expectRevert(bytes("REENTRANCY"));
        vault.redeemNative(10 ether, address(this));

        assertEq(yieldToken.balanceOf(address(vault)), 20 ether, "balance intact");
        assertEq(vault.s_yieldTokenBalance(), 20 ether, "accounting intact (vulnerable: 7 vs 12)");
        assertEq(vault.balanceOf(address(this)), 20 ether, "shares intact");
        assertEq(yieldToken.balanceOf(address(this)), 0, "no reentrant withdraw paid");
    }

    /// The vault still works: an honest redeem through a plain (non-reentrant) swap hop and a
    /// router withdraw outside any redeem both succeed and keep accounting == balance.
    function test_patched_redeemAndWithdrawStillWork() public {
        MockERC20 yieldToken = new MockERC20("weETH", "weETH");
        MockERC20 asset = new MockERC20("WETH", "WETH");
        MockERC20 hop = new MockERC20("HOP", "HOP"); // ordinary token on the swap path
        LendingRouter router = new LendingRouter();
        YieldVault vault = new YieldVault(yieldToken, asset);
        vault.setRouter(address(router));
        vault.setTradeTarget(address(hop));
        hop.mint(address(vault), 1000 ether);

        yieldToken.mint(address(this), 20 ether);
        yieldToken.approve(address(vault), type(uint256).max);
        vault.seed(address(this), 20 ether, 20 ether);

        // Redeem: the trade sends 3 yield tokens out; accounting drops by exactly 3.
        vault.redeemNative(10 ether, address(this));
        assertEq(yieldToken.balanceOf(address(vault)), 17 ether, "balance after redeem");
        assertEq(vault.s_yieldTokenBalance(), 17 ether, "accounting after redeem");
        assertEq(vault.balanceOf(address(this)), 10 ether, "shares burned");
        assertEq(asset.balanceOf(address(this)), 10 ether / 1e6 + 1, "asset paid");

        // Withdraw request through the router, outside a redeem: 5 tokens leave, accounting follows.
        address user = makeAddr("user");
        router.initiateWithdraw(user, address(vault), "");
        assertEq(yieldToken.balanceOf(user), 5 ether, "withdraw paid");
        assertEq(yieldToken.balanceOf(address(vault)), 12 ether, "balance after withdraw");
        assertEq(vault.s_yieldTokenBalance(), 12 ether, "accounting after withdraw");

        // The lock is released after each call: a second redeem works too.
        vault.redeemNative(10 ether, address(this));
        assertEq(vault.s_yieldTokenBalance(), yieldToken.balanceOf(address(vault)), "accounting == balance");
    }
}
