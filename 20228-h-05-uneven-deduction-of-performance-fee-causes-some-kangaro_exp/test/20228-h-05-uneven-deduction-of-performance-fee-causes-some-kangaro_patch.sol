// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): KangarooVault.getTokenPrice
// subtracts premiumCollected.mulWadDown(performanceFee) while a position is open, the
// fee _resetTrade already charges. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/20228-h-05-uneven-deduction-of-performance-fee-causes-some-kangaro.sol";

// Patch verification for finding 20228 (KangarooVault.getTokenPrice omits the pending
// performance fee). The control (the uneven payout on the original code) is the PoC's
// own test, test/20228-h-05-uneven-deduction-of-performance-fee-causes-some-kangaro_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnevenPerformanceFeePatchTest is Test {
    address internal constant USER2 = 0x0000000000000000000000000000000000002222;
    address internal constant USER3 = 0x0000000000000000000000000000000000003333;
    address internal constant FEE_SINK = 0x000000000000000000000000000000000000Fee5;

    /// Same run, patched vault: the open price is 1.4e18, so the exploit's check for
    /// the inflated 1.5e18 reverts before either holder is paid.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        KangarooVault vault = exploit.vault();
        MockERC20 susd = exploit.susd();

        assertEq(vault.getTokenPrice(), 1.4e18, "open price nets the fee");
        assertEq(vault.balanceOf(USER2), 10e18, "u2 shares");
        assertEq(vault.balanceOf(USER3), 10e18, "u3 shares");

        vm.expectRevert(bytes("open price wrong"));
        exploit.run();

        // The require fires before any withdrawal, so both holders keep their shares
        // and the fee was never taken.
        assertEq(vault.balanceOf(USER2), 10e18, "u2 shares unchanged");
        assertEq(vault.balanceOf(USER3), 10e18, "u3 shares unchanged");
        assertEq(susd.balanceOf(address(vault)), 30e18, "vault sUSD unchanged");
        assertEq(susd.balanceOf(FEE_SINK), 0, "fee not taken");
        assertEq(susd.balanceOf(USER2), 0, "u2 unpaid");
        assertEq(susd.balanceOf(USER3), 0, "u3 unpaid");
        assertEq(exploit.payout2(), 0, "payout2");
        assertEq(exploit.payout3(), 0, "payout3");
        console2.log("patched open price");
        console2.log(vault.getTokenPrice());
    }

    /// Honest exits share the fee. One holder before _resetTrade and one after, or
    /// both after, each receive 14e18. A zero fee leaves the old 1.5e18 price.
    function test_patched_equalHoldersShareTheFee() public {
        (KangarooVault vault, MockERC20 susd) = _seed(0.2e18);
        assertEq(vault.getTokenPrice(), 1.4e18, "open price");

        uint256 first = vault.withdraw(USER2);
        vault.resetTrade();
        uint256 late = vault.withdraw(USER3);

        assertEq(first, 14e18, "first-out");
        assertEq(late, 14e18, "last-out");
        assertEq(first, late, "equal deposits, equal payouts");
        assertEq(susd.balanceOf(FEE_SINK), 2e18, "fee sink");
        assertEq(susd.balanceOf(address(vault)), 0, "vault emptied");
        console2.log("split before/after reset");
        console2.log(first);
        console2.log(late);

        // Both wait for the close. Price after reset is the same 1.4e18.
        (vault, susd) = _seed(0.2e18);
        vault.resetTrade();
        assertEq(vault.getTokenPrice(), 1.4e18, "post-reset price");
        assertEq(susd.balanceOf(FEE_SINK), 2e18, "fee taken on reset");
        assertEq(vault.withdraw(USER2), 14e18, "after reset, holder 2");
        assertEq(vault.withdraw(USER3), 14e18, "after reset, holder 3");
        assertEq(susd.balanceOf(address(vault)), 0, "vault emptied after reset");

        // No performance fee: the premium stays in the price, and reset takes nothing.
        (vault, susd) = _seed(0);
        assertEq(vault.getTokenPrice(), 1.5e18, "zero fee open price");
        assertEq(vault.withdraw(USER2), 15e18, "zero fee first");
        vault.resetTrade();
        assertEq(susd.balanceOf(FEE_SINK), 0, "no fee");
        assertEq(vault.withdraw(USER3), 15e18, "zero fee last");
    }

    function _seed(uint256 performanceFee) internal returns (KangarooVault vault, MockERC20 susd) {
        susd = new MockERC20();
        Exchange exchange = new Exchange(1e18);
        PerpMarket perp = new PerpMarket();
        vault = new KangarooVault(susd, exchange, perp, FEE_SINK);
        susd.mint(address(vault), 30e18);
        vault.seed(20e18, 10e18, performanceFee, USER2, USER3, 10e18);
    }
}
