// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// WithdrawRequestBase._getValueOfSplitFinalizedWithdrawRequest multiplies by the borrow
// token's precision and divides by the redemption token's precision, both read from the
// tokens' decimals(), the fix Notional shipped in leveraged-vaults PR #102. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35118-h-5-incorrect-valuation-of-vault-share-sherlock-notional-lev.sol";

// Patch verification for finding 35118 (Sherlock 2024-06 Notional H-5).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35118-h-5-incorrect-valuation-of-vault-share-sherlock-notional-lev_exp.sol.
//
// Run offline: cd 35118-h-5-incorrect-valuation-of-vault-share-sherlock-notional-lev_exp && forge test --offline -vv
contract ShareValuationPatchTest is Test {
    uint256 constant BUGGY = 500000000000000000000;
    uint256 constant FAIR = 500000000;

    function _request() internal pure returns (WithdrawRequest memory w, SplitWithdrawRequest memory s) {
        w = WithdrawRequest({vaultShares: 5e8});
        s = SplitWithdrawRequest({totalWithdraw: 100 ether, totalVaultShares: 10e8});
    }

    /// Same attack, patched valuation: the split request is worth 500e6 USDC units, so the
    /// exploit's own require(buggy == BUGGY) fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken usdc = e.usdc();
        WithdrawRequestBase vault = e.vault();
        assertEq(usdc.balanceOf(address(vault)), BUGGY, "setup: vault liquidity");

        vm.expectRevert(bytes("buggy value"));
        e.run();

        // Nothing left the vault and the exploit holds no USDC.
        assertEq(usdc.balanceOf(address(vault)), BUGGY, "vault keeps all its USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.borrowed(), 0, "no borrow recorded");

        // The same request, borrowed directly, is now paid at its fair value only.
        (WithdrawRequest memory w, SplitWithdrawRequest memory s) = _request();
        assertEq(vault.quote(w, s), FAIR, "quote is the fair 500e6");
        uint256 got = vault.borrow(w, s);
        assertEq(got, FAIR, "borrow pays 500 USDC");
        assertEq(usdc.balanceOf(address(this)), FAIR, "borrower holds 500e6 units");
        assertEq(usdc.balanceOf(address(vault)), BUGGY - FAIR, "vault paid only the fair share");
    }

    /// The patched valuation still prices honest requests correctly: it matches the fair
    /// helper, the same-token branch is unchanged, and a pair with the decimals the other
    /// way round (18-decimal borrow, 6-decimal redemption) is scaled up correctly.
    function test_patched_valuationMatchesFairValue() public {
        Exploit e = new Exploit();
        WithdrawRequestBase vault = e.vault();
        (WithdrawRequest memory w, SplitWithdrawRequest memory s) = _request();
        assertEq(vault.quote(w, s), vault.fairValue(w, s), "quote == fairValue");

        // Same borrow and redemption token: no exchange rate, half of the 100e18 withdraw.
        MiniToken t = new MiniToken("T", "T", 18);
        TradingModule trading = new TradingModule();
        WithdrawRequestBase same = new WithdrawRequestBase(t, t, trading);
        assertEq(same.quote(w, s), 50 ether, "same-token branch unchanged");

        // 18-decimal borrow token, 6-decimal redemption token: 100 RT (100e6) at 10 BT each,
        // half the shares -> 500 BT = 500e18.
        MiniToken bt18 = new MiniToken("BT", "BT", 18);
        MiniToken rt6 = new MiniToken("RT6", "RT6", 6);
        WithdrawRequestBase swapped = new WithdrawRequestBase(bt18, rt6, trading);
        SplitWithdrawRequest memory s6 = SplitWithdrawRequest({totalWithdraw: 100e6, totalVaultShares: 10e8});
        assertEq(swapped.quote(w, s6), 500 ether, "6 -> 18 decimals scaled up");

        // And an honest borrow transfers exactly the quoted value.
        bt18.mint(address(swapped), 1000 ether);
        assertEq(swapped.borrow(w, s6), 500 ether, "borrow returns 500e18");
        assertEq(bt18.balanceOf(address(this)), 500 ether, "borrower paid 500 BT");
    }
}
