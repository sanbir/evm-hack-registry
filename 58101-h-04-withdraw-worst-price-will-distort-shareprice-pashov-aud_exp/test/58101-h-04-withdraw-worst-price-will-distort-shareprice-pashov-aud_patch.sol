// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.withdraw always rewrites
// last.sharePrice to totalAssets / totalSupply after the payout, as Pashov's H-04
// recommendation asks ("update last.sharePrice after deposit()/withdraw()"). Everything
// else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58101-h-04-withdraw-worst-price-will-distort-shareprice-pashov-aud.sol";

// Patch verification for finding 58101 (Astrolab H-04, worst-price withdraw leaves
// last.sharePrice stale). The control (the next depositor is minted 2,700 shares on the
// original code) is the PoC's own test,
// test/58101-h-04-withdraw-worst-price-will-distort-shareprice-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58101PatchTest is Test {
    uint256 internal constant DEPOSIT = 378_000;

    Asset internal asset;
    Vault internal vault;
    Holder internal lp;
    Holder internal alice;
    Holder internal bob;

    /// Same state the exploit builds: 10,000 shares, Alice and Bob each request 2,000 at
    /// price 60, yield doubles the assets, both claims become claimable, Alice withdraws.
    function _prepare() internal {
        asset = new Asset();
        vault = new Vault(asset, false); // the vulnerable configuration of the PoC
        lp = new Holder();
        alice = new Holder();
        bob = new Holder();
        vault.seed(address(lp), address(alice), address(bob));
        alice.request(vault, 2_000);
        bob.request(vault, 2_000);
        vault.realizeYield();
        vault.syncPrice();
        vault.realizeClaims();
        alice.withdraw(vault, 2_000);
    }

    /// Same run, patched vault: after Alice's cheap withdraw the vault's price is the fair
    /// 135, not 140, so the exploit's check that it saw the distorted price reverts. Re-built
    /// by hand, the same state mints the next depositor the fair 2,800 shares.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("distorted price"));
        e.run();
        assertEq(e.vault().balanceOf(address(this)), 0, "run rolled back: no short mint");

        _prepare();
        assertEq(asset.balanceOf(address(alice)), 120_000, "Alice still paid at her request price 60");
        assertEq(vault.totalAssets(), 1_080_000, "assets after the payout");
        assertEq(vault.totalSupply(), 8_000, "supply after the burn");
        (uint256 lastPrice) = vault.last();
        assertEq(lastPrice, 135, "last.sharePrice rewritten to assets/supply");
        assertEq(vault.sharePrice(), 135, "share price is the fair 135, not 140");

        asset.mint(address(this), DEPOSIT);
        asset.approve(address(vault), DEPOSIT);
        uint256 minted = vault.deposit(DEPOSIT, address(this));
        assertEq(minted, 2_800, "next depositor minted the fair 2,800 shares, not 2,700");
        assertEq(vault.balanceOf(address(this)), 2_800, "shares received");
        console2.log("patched sharePrice after Alice's withdraw", vault.sharePrice());
        console2.log("patched shares minted for 378000 units", minted);
    }

    /// The patched withdraw still serves the remaining holders: Bob's claim is paid at his
    /// request price, a withdraw without a request is paid at the current price and leaves
    /// it unchanged, and the last holder can empty the vault (no division by zero).
    function test_patched_withdrawalsStillWork() public {
        _prepare();

        bob.withdraw(vault, 2_000);
        assertEq(asset.balanceOf(address(bob)), 120_000, "Bob paid 2,000 x his request price 60");
        assertEq(vault.totalClaimableRedemption(), 0, "no claims left");
        assertEq(vault.sharePrice(), 160, "960,000 assets / 6,000 shares");
        (uint256 lastPrice) = vault.last();
        assertEq(lastPrice, 160, "last.sharePrice tracks assets/supply");

        lp.withdraw(vault, 1_000);
        assertEq(asset.balanceOf(address(lp)), 160_000, "no request: paid at the current price 160");
        assertEq(vault.sharePrice(), 160, "a fair-price withdraw leaves the price unchanged");

        lp.withdraw(vault, 5_000);
        assertEq(asset.balanceOf(address(lp)), 960_000, "LP receives the rest");
        assertEq(vault.totalSupply(), 0, "vault emptied");
        assertEq(vault.totalAssets(), 0, "no assets stranded");
    }

    /// Deposits round-trip at the same price on the patched vault: a depositor who withdraws
    /// right away (no request) gets back exactly what was paid.
    function test_patched_depositThenWithdrawRoundTrip() public {
        _prepare();
        Holder carol = new Holder();
        asset.mint(address(this), DEPOSIT);
        asset.approve(address(vault), DEPOSIT);
        uint256 minted = vault.deposit(DEPOSIT, address(carol));
        assertEq(minted, 2_800, "minted at 135");

        carol.withdraw(vault, minted);
        assertEq(asset.balanceOf(address(carol)), DEPOSIT, "2,800 x 135 = 378,000 back");
        assertEq(vault.sharePrice(), 135, "price unchanged");
    }
}
