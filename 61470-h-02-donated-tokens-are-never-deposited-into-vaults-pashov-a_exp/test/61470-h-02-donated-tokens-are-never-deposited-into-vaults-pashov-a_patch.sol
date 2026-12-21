// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultEscrow.tvl()
// counts an internal assetBalance instead of the raw ERC20 balance, as Blueberry
// did in commit 6d40ff8. Donations never increment that balance. Everything else
// is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61470-h-02-donated-tokens-are-never-deposited-into-vaults-pashov-a.sol";

// Patch verification for finding 61470 (donated tokens inflate share price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61470-h-02-donated-tokens-are-never-deposited-into-vaults-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61470PatchTest is Test {
    address internal constant SINK = address(0x000000000000000000000000000000000000D00d);
    address internal constant HONEST = address(0xBEEF);

    /// Same attack, patched escrow: the donation no longer lifts totalAssets, so
    /// the run's own check that the share price doubled reverts and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        HyperEvmVault vault = e.vault();
        VaultEscrow escrow = e.escrow();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("share price not inflated by donation"));
        e.run();

        // The run was rolled back: no donation sat on the escrow, the honest user
        // holds no shares, and the sink was not marked.
        assertEq(token.balanceOf(address(escrow)), 0, "escrow holds no donated tokens");
        assertEq(vault.balanceOf(HONEST), 0, "honest user was never trapped");
        assertEq(vault.totalSupply(), 0, "no shares outstanding");
        assertEq(marker.balanceOf(SINK), 0, "harm magnitude not realized");
        assertFalse(e.honestRedeemReverted(), "honest redemption path never ran");
    }

    /// Honest deposits and redemptions still settle 1:1, and a donation sitting on
    /// the escrow does not change totalAssets or block a later redeem.
    function test_patched_depositRedeemIgnoresDonation() public {
        MiniToken token = new MiniToken();
        L1Vault l1vault = new L1Vault(token);
        VaultEscrow escrow = new VaultEscrow(address(token), address(l1vault));
        HyperEvmVault vault = new HyperEvmVault(address(token));
        vault.addEscrow(address(escrow));
        escrow.setWrapper(address(vault));

        token.mint(address(this), 300);
        token.approve(address(vault), type(uint256).max);

        uint256 shares = vault.deposit(100, address(this));
        assertEq(shares, 100, "first deposit mints 100 shares");
        assertEq(vault.totalAssets(), 100, "tvl equals L1 equity");
        assertEq(vault.totalSupply(), 100, "supply");

        token.mint(address(this), 100);
        token.transfer(address(escrow), 100);
        assertEq(token.balanceOf(address(escrow)), 100, "donation sits on the escrow");
        assertEq(vault.totalAssets(), 100, "donation is not counted in totalAssets");
        assertEq(escrow.tvl(), 100, "tvl ignores the raw donated balance");

        uint256 honestShares = vault.deposit(200, HONEST);
        assertEq(honestShares, 200, "honest deposit priced at the uninflated 1:1");
        assertEq(vault.totalAssets(), 300, "equity 100 + 200");
        assertEq(vault.balanceOf(HONEST), 200, "honest shares");

        uint256 beforeRedeem = token.balanceOf(address(this));
        uint256 assetsOut = vault.redeem(100, address(this));
        assertEq(assetsOut, 100, "first depositor redeems 100");
        assertEq(token.balanceOf(address(this)), beforeRedeem + 100, "first depositor received 100");

        escrow.advanceL1Block();

        vm.prank(HONEST);
        uint256 honestOut = vault.redeem(200, HONEST);
        assertEq(honestOut, 200, "honest user redeems the 200 they deposited");
        assertEq(token.balanceOf(HONEST), 200, "honest user received 200");
        assertEq(vault.totalSupply(), 0, "all shares burned");
        assertEq(token.balanceOf(address(escrow)), 100, "donation remains uncounted, not a lock");
    }
}
