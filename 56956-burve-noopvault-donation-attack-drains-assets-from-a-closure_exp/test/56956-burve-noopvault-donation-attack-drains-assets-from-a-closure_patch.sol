// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NoopVault overrides
// _decimalsOffset() to return 2, the fix Burve shipped in commit 2460f2b.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure.sol";

// Patch verification for finding 56956 (NoopVault donation / inflation attack).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56956PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched vault: the 1-wei first deposit mints 100 shares, so
    /// the exploit's check that it minted the first share fails and the honest
    /// deposit is never taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        NoopVault vault = e.vault();
        Depositor victim = e.victim();

        vm.expectRevert(bytes("front-run did not mint the first share"));
        e.run();

        // The run was rolled back: the victim never deposited, the sink is empty,
        // and the vault still has no shares outstanding.
        assertEq(asset.balanceOf(address(victim)), 0, "victim never received the 1e18");
        assertEq(vault.balanceOf(address(victim)), 0, "victim holds no shares");
        assertEq(asset.balanceOf(SINK), 0, "no loss marked at the sink");
        assertEq(vault.totalSupply(), 0, "vault still empty");
        assertEq(asset.balanceOf(address(vault)), 0, "vault holds no assets");
        assertEq(e.victimSharesReceived(), 0, "honest deposit never ran");
        assertEq(e.harmMagnitude(), 0, "no harm recorded");
    }

    /// An honest depositor can still deposit and redeem, and the same donation
    /// sequence that zeroed the original vault now mints the victim shares.
    function test_patched_depositRedeemAndDonationLeaveShares() public {
        Asset asset = new Asset("Berachain Gov Token", "BGT");
        NoopVault vault = new NoopVault(ERC20(address(asset)), "NoopVault BGT", "nvBGT");

        asset.mint(address(this), 1e18);
        asset.approve(address(vault), type(uint256).max);
        uint256 shares = vault.deposit(1e18, address(this));
        assertEq(shares, 1e20, "first 1e18 deposit mints 1e18 * 100 virtual shares");
        assertEq(vault.previewRedeem(shares), 1e18, "redeem preview returns the deposit");

        uint256 back = vault.redeem(shares, address(this), address(this));
        assertEq(back, 1e18, "honest redeem returns the assets");
        assertEq(asset.balanceOf(address(this)), 1e18, "depositor holds the assets again");

        // Replay the attack amounts against a fresh patched vault, without the
        // exploit's require()s: the victim must receive shares and redeem assets.
        Asset asset2 = new Asset("Berachain Gov Token", "BGT");
        NoopVault vault2 = new NoopVault(ERC20(address(asset2)), "NoopVault BGT", "nvBGT");
        Depositor victim = new Depositor();

        asset2.mint(address(this), 1 + 2e18);
        asset2.approve(address(vault2), type(uint256).max);
        uint256 attackerShares = vault2.deposit(1, address(this));
        assertEq(attackerShares, 100, "1 wei mints 100 shares with offset 2");
        asset2.transfer(address(vault2), 2e18);

        asset2.mint(address(victim), 1e18);
        uint256 victimShares = victim.depositAsset(vault2, asset2, 1e18);
        assertGt(victimShares, 0, "honest 1e18 deposit is not rounded to zero");
        uint256 victimBack = victim.redeemAll(vault2);
        assertGt(victimBack, 0, "victim can redeem assets");
        emit log_named_uint("victim shares after donation", victimShares);
        emit log_named_uint("victim assets redeemed", victimBack);
    }
}
