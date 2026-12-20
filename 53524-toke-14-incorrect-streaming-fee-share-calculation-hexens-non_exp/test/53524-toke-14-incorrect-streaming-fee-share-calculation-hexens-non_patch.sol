// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeVault prices the
// streaming fee from profit, as Tokemak shipped in AutopoolFees commit a3bc0c6.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non.sol";

// Patch verification for finding 53524 (TOKE-14).
// The control (the total-assets fee pays the sink 99999999999999999999 on the
// original code) is the PoC's own test,
// test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53524PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant LP = address(0xA11CE);

    /// Same run, patched vault: the streaming fee is 10 percent of the 100 profit,
    /// so the minted shares are not 111111111111111111111. run() reverts on that
    /// check and the 99999999999999999999 payout is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("shares"));
        e.run();

        assertEq(e.asset().balanceOf(e.SINK()), 0, "sink unpaid after revert");
        assertEq(e.vault().totalAssets(), 0, "load rolled back");
        assertEq(e.vault().totalSupply(), 0, "supply rolled back");

        // Same seed and charge on a fresh patched vault, without the exploit's
        // buggy-value require, so the harm assertion can read the payout.
        Asset asset = new Asset();
        FeeVault vault = new FeeVault(asset, SINK, false);
        vault.load(1_000 ether, 1_000 ether);
        (uint256 shares, uint256 paid) = vault.chargeAndRedeem(1_000, 100 ether);
        assertEq(shares, 10101010101010101011, "profit-based shares");
        assertEq(paid, 10 ether, "fair fee");
        assertEq(asset.balanceOf(SINK), 10 ether, "sink gets the profit fee");
        assertTrue(paid != 99999999999999999999, "not the total-assets payout");
        console2.log("patched shares", shares);
        console2.log("patched paid", paid);
    }

    /// The patched vault still charges an honest streaming fee: 10 percent of
    /// 100 profit mints shares that redeem for 10, and the remaining 990 stay
    /// in the vault for the LP. Zero profit mints nothing.
    function test_patched_streamingFeeOnProfitStillWorks() public {
        Asset asset = new Asset();
        FeeVault vault = new FeeVault(asset, SINK, false);
        vault.load(1_000 ether, 1_000 ether);

        (uint256 shares, uint256 paid) = vault.chargeAndRedeem(1_000, 100 ether);
        assertEq(shares, 10101010101010101011, "shares");
        assertEq(paid, 10 ether, "paid");
        assertEq(asset.balanceOf(SINK), 10 ether, "sink");
        assertEq(vault.totalAssets(), 990 ether, "assets left");
        assertEq(vault.totalSupply(), 1_000 ether, "supply restored");
        assertEq(vault.balanceOf(LP), 1_000 ether, "lp shares");
        assertEq(vault.balanceOf(SINK), 0, "sink shares burned");

        Asset asset0 = new Asset();
        FeeVault vault0 = new FeeVault(asset0, SINK, false);
        vault0.load(1_000 ether, 1_000 ether);
        (uint256 shares0, uint256 paid0) = vault0.chargeAndRedeem(1_000, 0);
        assertEq(shares0, 0, "no profit, no shares");
        assertEq(paid0, 0, "no profit, no payout");
        assertEq(asset0.balanceOf(SINK), 0, "sink empty");
        assertEq(vault0.totalAssets(), 1_000 ether, "assets unchanged");
    }
}
