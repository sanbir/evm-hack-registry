// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): pending redeem
// requests are deducted from totalSupply() and from the escrow used for pricing,
// the accounting Blueberry shipped in commit da4e350. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61454-h-01-unapproved-requests-are-not-deducted-from-total-assets.sol";

// Patch verification for finding 61454 (H-01: unapproved requests are not
// deducted from total assets). The control (the vault becomes insolvent on the
// original code) is the PoC's own test,
// test/61454-h-01-unapproved-requests-are-not-deducted-from-total-assets_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnapprovedRequestsPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant UNIT = 1e6;
    uint256 internal constant WHALE_DEP = 900_000 * UNIT;
    uint256 internal constant LATE_DEP = 100_000 * UNIT;
    uint256 internal constant LOSS = 100_000 * UNIT;

    /// Same attack, patched vault: after the whale's request the remaining
    /// supply and escrow no longer count the reserved 900,000, so the late
    /// redeemer is priced at 0 after the loss. Outstanding claims equal escrow
    /// and the exploit's insolvency check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = e.marker();
        MiniToken asset = e.asset();
        HyperEvmVault vault = e.vault();

        vm.expectRevert(bytes("vault not over-promised"));
        e.run();

        // The run was rolled back: no insolvency marked, the vault is empty.
        assertEq(marker.balanceOf(SINK), 0, "no deficit marked");
        assertEq(asset.balanceOf(address(vault)), 0, "run rolled back");
        assertEq(vault.totalRedeemRequests(), 0, "no outstanding claims");
    }

    /// Honest users can still deposit, request, and finalize. A pending request
    /// is excluded from supply and from the pricing escrow, a later depositor
    /// is minted at that adjusted price, and both redeemers are paid in full.
    function test_patched_redeemAndDepositStillWork() public {
        MiniToken asset = new MiniToken("HyperEvm USD", "hUSD");
        HyperEvmVault vault = new HyperEvmVault(asset);
        Honest whale = new Honest(vault, asset);
        Honest late = new Honest(vault, asset);
        Honest joiner = new Honest(vault, asset);

        asset.mint(address(whale), WHALE_DEP);
        asset.mint(address(late), LATE_DEP);
        whale.deposit(WHALE_DEP);
        late.deposit(LATE_DEP);

        assertEq(vault.totalSupply(), WHALE_DEP + LATE_DEP, "supply after deposits");
        assertEq(asset.balanceOf(address(vault)), WHALE_DEP + LATE_DEP, "escrow after deposits");

        whale.requestAll();
        assertEq(vault.claimOf(address(whale)), WHALE_DEP, "whale claim locked at price 1");
        assertEq(vault.totalRedeemRequests(), WHALE_DEP, "pending assets");
        assertEq(vault.totalSupply(), LATE_DEP, "pending shares leave supply");
        assertEq(asset.balanceOf(address(vault)), WHALE_DEP + LATE_DEP, "assets still escrowed");

        // A new depositor is priced against the remaining 100,000 / 100,000.
        asset.mint(address(joiner), LATE_DEP);
        joiner.deposit(LATE_DEP);
        assertEq(vault.balanceOf(address(joiner)), LATE_DEP, "joiner minted 1:1 at adjusted price");
        assertEq(vault.totalSupply(), LATE_DEP + LATE_DEP, "supply after join");

        late.requestAll();
        assertEq(vault.claimOf(address(late)), LATE_DEP, "late claim at price 1");

        uint256 whalePaid = whale.finalize();
        uint256 latePaid = late.finalize();
        assertEq(whalePaid, WHALE_DEP, "whale paid in full");
        assertEq(latePaid, LATE_DEP, "late paid in full");
        assertEq(asset.balanceOf(address(whale)), WHALE_DEP, "whale received assets");
        assertEq(asset.balanceOf(address(late)), LATE_DEP, "late received assets");
        assertEq(vault.totalRedeemRequests(), 0, "pending assets cleared");
        assertEq(vault.totalSupply(), LATE_DEP, "only joiner shares remain");
        assertEq(asset.balanceOf(address(vault)), LATE_DEP, "joiner assets remain");
    }

    /// After a loss that consumes only the unreserved assets, the remaining
    /// shareholder's request is priced at the reduced share price and the
    /// outstanding claims stay within escrow.
    function test_patched_lossHitsRemainingShareholders() public {
        MiniToken asset = new MiniToken("HyperEvm USD", "hUSD");
        HyperEvmVault vault = new HyperEvmVault(asset);
        Honest whale = new Honest(vault, asset);
        Honest late = new Honest(vault, asset);

        asset.mint(address(whale), WHALE_DEP);
        asset.mint(address(late), LATE_DEP);
        whale.deposit(WHALE_DEP);
        late.deposit(LATE_DEP);

        whale.requestAll();
        vault.simulateLoss(LOSS);

        late.requestAll();
        assertEq(vault.claimOf(address(whale)), WHALE_DEP, "whale claim unchanged");
        assertEq(vault.claimOf(address(late)), 0, "late priced at remaining tvl 0");
        assertEq(vault.totalRedeemRequests(), WHALE_DEP, "claims equal remaining escrow");
        assertEq(asset.balanceOf(address(vault)), WHALE_DEP, "escrow after loss");
        assertLe(vault.totalRedeemRequests(), asset.balanceOf(address(vault)), "vault stays solvent");

        uint256 whalePaid = whale.finalize();
        uint256 latePaid = late.finalize();
        assertEq(whalePaid, WHALE_DEP, "whale paid reserved assets");
        assertEq(latePaid, 0, "late paid the post-loss price");
        assertEq(asset.balanceOf(address(vault)), 0, "escrow emptied");
    }
}
