// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OstiumVault.unlockDeposit()
// no longer adds the unlocked deposit's discount to the trader-PnL accumulators
// (accPnlPerToken / accPnlPerTokenUsed). It books it in accDiscountsPerToken, which
// maxAccPnlPerToken() subtracts from PRECISION_18 + accRewardsPerToken, so the share
// price drops by the discount per token whatever the sign of trader PnL (Pashov's
// recommendation: distribute the discount by decreasing accRewardsPerToken).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, OstiumVault, MiniToken, MarkerToken} from
    "../patch/src/test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader.sol";

// Patch verification for finding 65199 (Ostium H-01). The control (the vault is left
// insolvent on the original code) is the PoC's own test,
// test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65199PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant ALICE_DEPOSIT = 800e18;
    uint256 internal constant TRADER_LOSS = 100e18;
    uint256 internal constant BOB_ASSETS = 100e18;
    uint256 internal constant BOB_DISCOUNT = 120e18;

    /// Same run, patched vault: unlocking marks the share price down, so the run's
    /// check that the price did not move fails and no shortfall is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OstiumVault vault = e.vault();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("price changed: bug absent"));
        e.run();

        // The run was rolled back: no insolvency shortfall marked.
        assertEq(marker.balanceOf(SINK), 0, "no shortfall marked");
        assertEq(e.shortfall(), 0, "no shortfall recorded");
        assertEq(vault.totalSupply(), 0, "run rolled back");

        // Replay the same four steps directly on a patched vault and check solvency.
        (OstiumVault v, MiniToken asset) = _scenario();
        uint256 priceBefore = v.shareToAssetsPrice();
        v.unlockDeposit(1, address(this));

        uint256 assets = asset.balanceOf(address(v));
        emit log_named_uint("share price before unlock", priceBefore);
        emit log_named_uint("share price after unlock ", v.shareToAssetsPrice());
        emit log_named_int("accPnlPerTokenUsed after ", v.accPnlPerTokenUsed());
        emit log_named_uint("backing assets           ", assets);
        emit log_named_uint("market cap (supply*price)", v.marketCap());

        assertEq(priceBefore, 1e18, "price 1.0 before unlock");
        assertLt(v.shareToAssetsPrice(), priceBefore, "price marked down");
        assertEq(assets, 1000e18, "vault holds 1000e18");
        assertLe(v.marketCap(), assets, "vault solvent: supply*price <= assets");
    }

    /// Honest flow on the patched vault: the discount lowers the price by exactly
    /// the per-token discount, trader PnL is left alone, Bob gets his shares, and
    /// a later deposit is priced at the new share price.
    function test_patched_unlockSocializesDiscountAndVaultStillWorks() public {
        (OstiumVault v, MiniToken asset) = _scenario();
        int256 pnlBefore = v.accPnlPerToken();
        int256 pnlUsedBefore = v.accPnlPerTokenUsed();
        assertEq(pnlUsedBefore, -0.125e18, "traders net-losing: -0.125 per token");

        v.unlockDeposit(1, address(0xB0B));

        uint256 supply = v.totalSupply();
        assertEq(supply, 1020e18, "800 + 220 shares");
        uint256 delta = (BOB_DISCOUNT * 1e18 + supply - 1) / supply; // ceil, as unlockDeposit
        assertEq(v.accDiscountsPerToken(), delta, "discount booked per token");
        assertEq(v.shareToAssetsPrice(), 1e18 - delta, "price = 1.0 - discount per token");
        assertEq(v.shareToAssetsPrice(), 882352941176470588, "0.8824");

        // Trader PnL accumulators are untouched by the unlock.
        assertEq(v.accPnlPerToken(), pnlBefore, "accPnlPerToken unchanged");
        assertEq(v.accPnlPerTokenUsed(), pnlUsedBefore, "accPnlPerTokenUsed unchanged");

        // Bob receives his 220 shares, the lock is cleared.
        assertEq(v.balanceOf(address(0xB0B)), 220e18, "Bob's shares released");
        assertEq(v.balanceOf(address(v)), 0, "no locked shares left");
        assertEq(v.totalLockedDiscounts(), 0, "no pending discounts");
        assertEq(v.lockedDepositNft().ownerOf(1), address(0), "NFT burned");

        // A new depositor pays the new (lower) price: 88.2352941176470588 assets -> 100 shares.
        asset.mint(address(this), 100e18);
        uint256 shares = v.deposit(88235294117647058800, address(0xCAFE));
        assertEq(shares, 100e18, "deposit priced at the new share price");
        assertLe(v.marketCap(), asset.balanceOf(address(v)), "still solvent after deposit");
    }

    /// With trader PnL at zero the original code already marked the price down; the
    /// patched vault gives the same price there.
    function test_patched_sameResultWithZeroPnl() public {
        MiniToken asset = new MiniToken();
        OstiumVault v = new OstiumVault(asset);
        asset.mint(address(this), 1000e18);
        asset.approve(address(v), type(uint256).max);

        v.deposit(800e18, address(this));
        v.makeLockedDeposit(1, 100e18, 100e18, address(this));
        v.unlockDeposit(1, address(this));
        // 100e18 discount over 1000e18 shares -> price 0.9, market cap 900 = assets.
        assertEq(v.shareToAssetsPrice(), 0.9e18, "price 0.9 (same as the original code)");
        assertEq(v.marketCap(), 900e18, "market cap 900");
        assertEq(asset.balanceOf(address(v)), 900e18, "assets 900");
        assertEq(v.accPnlPerTokenUsed(), 0, "trader PnL still zero");
    }

    /// Steps 1-3 of the PoC: Alice deposits 800, traders lose 100, Bob locks 100 + 120 discount.
    function _scenario() internal returns (OstiumVault v, MiniToken asset) {
        asset = new MiniToken();
        v = new OstiumVault(asset);
        asset.mint(address(this), ALICE_DEPOSIT + TRADER_LOSS + BOB_ASSETS);
        asset.approve(address(v), type(uint256).max);
        v.deposit(ALICE_DEPOSIT, address(this));
        v.applyTraderLoss(TRADER_LOSS);
        v.makeLockedDeposit(1, BOB_ASSETS, BOB_DISCOUNT, address(this));
    }
}
