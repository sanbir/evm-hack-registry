// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): tvl() adds same-block
// in-flight USDC, the correction Blueberry shipped in commit 18abb506. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack
// it runs.
import "../patch/src/test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.sol";

// Patch verification for finding 61494 (H-01: Escrow.tvl() does not add in-flight
// USDC). The control (the attack succeeds on the original code) is the PoC's own
// test, test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract EscrowTvlPatchTest is Test {
    /// Same attack, patched escrow: after the same-block bridge, tvl() is 1000e18
    /// rather than 500e18, so the exploit's understated-TVL check reverts and the
    /// 250 USDC extraction never happens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        HyperliquidEscrow escrow = e.escrow();
        ShareToken shareToken = e.shareToken();

        vm.expectRevert(bytes("buggy tvl"));
        e.run();

        // run() rolled back: no seed, no excess shares, no profit.
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow empty");
        assertEq(shareToken.totalSupply(), 0, "no shares minted");
        assertEq(e.attackerShares(), 0, "no excess shares");
        assertEq(e.attackerProfit(), 0, "no profit");
        assertEq(usdc.balanceOf(address(e)), 0, "exploit holds no USDC");
    }

    /// Honest users still seed, deposit, and redeem. A same-block USDC bridge
    /// keeps TVL whole, a later depositor mints the fair share amount, and
    /// redeeming those shares returns the deposited USDC.
    function test_patched_sameBlockBridgeKeepsFairSharePrice() public {
        MockERC20 usdc = new MockERC20("USDC", 6);
        ShareToken shareToken = new ShareToken();
        HyperliquidEscrow escrow = new HyperliquidEscrow(usdc, shareToken);

        usdc.mint(address(this), 1500e6);
        usdc.approve(address(escrow), type(uint256).max);

        escrow.seed(1000e6);
        assertEq(escrow.tvl(), 1000e18, "tvl after seed");
        assertEq(shareToken.balanceOf(address(this)), 1000e18, "seed shares");

        escrow.bridgeUsdcToL1(500e6);
        assertEq(usdc.balanceOf(address(escrow)), 500e6, "evm balance after bridge");
        assertEq(escrow.tvl(), 1000e18, "tvl includes in-flight");
        assertEq(escrow.tvlCorrect(), 1000e18, "matches tvlCorrect");

        uint256 minted = escrow.deposit(500e6);
        assertEq(minted, 500e18, "fair shares at whole tvl");
        assertEq(shareToken.totalSupply(), 1500e18, "supply after fair deposit");

        escrow.settleBridge(500e6);
        assertEq(usdc.balanceOf(address(escrow)), 1500e6, "settled balance");
        assertEq(escrow.tvl(), 1500e18, "tvl after settle");

        uint256 before = usdc.balanceOf(address(this));
        uint256 assetsOut = escrow.redeem(minted);
        uint256 got = usdc.balanceOf(address(this)) - before;
        assertEq(assetsOut, 500e18, "redeem assets");
        assertEq(got, 500e6, "depositor gets 500 USDC back");
        assertEq(shareToken.balanceOf(address(this)), 1000e18, "seed shares remain");
        assertEq(usdc.balanceOf(address(escrow)), 1000e6, "honest liquidity remains");
    }
}
