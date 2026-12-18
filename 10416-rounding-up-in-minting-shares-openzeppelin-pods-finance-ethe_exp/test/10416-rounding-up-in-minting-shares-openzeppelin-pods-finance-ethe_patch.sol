// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseVault._processDeposit
// rounds the shares of a queued deposit down instead of up, the fix Pods Finance shipped
// in yield-contracts PR #46 (commit a211420). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe.sol";

// Patch verification for finding 10416 (queued deposits mint shares rounded up).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding10416PatchTest is Test {
    /// Same attack, patched vault: the 1-wei deposit mints 0 shares, so the exploit's
    /// check that it received the extra share fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BaseVault vault = e.vault();
        Asset10416 asset = e.asset();

        vm.expectRevert(bytes("extra share"));
        e.run();

        // Nothing left the vault: the other shareholders keep all 1000e18 assets.
        assertEq(asset.balanceOf(address(vault)), 1000 ether, "vault assets intact");
        assertEq(asset.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(vault.balanceOf(address(e)), 0, "no share minted");
        assertEq(vault.totalSupply(), 100, "supply unchanged");

        // The same 1-wei deposit, outside the reverting run: it mints 0 shares.
        asset.mint(address(this), 1);
        vault.processQueuedDeposit(address(this), 1);
        assertEq(vault.lastShares(), 0, "1 wei rounds down to 0 shares");
        assertEq(vault.balanceOf(address(this)), 0, "no share to redeem");
        assertEq(vault.totalSupply(), 100, "supply still 100");
        console2.log("patched shares for a 1-wei deposit", vault.lastShares());
    }

    /// The patched vault still serves honest depositors: a deposit worth whole shares
    /// mints them, a fractional remainder rounds down, and redeeming pays the fair value.
    function test_patched_depositMintsFairSharesAndRedeems() public {
        Asset10416 asset = new Asset10416();
        BaseVault vault = new BaseVault(asset);
        asset.mint(address(vault), 1000 ether);

        // 10e18 assets at 10e18 per share = exactly 1 share.
        asset.mint(address(this), 10 ether);
        vault.processQueuedDeposit(address(this), 10 ether);
        assertEq(vault.lastShares(), 1, "10e18 -> 1 share");
        assertEq(vault.balanceOf(address(this)), 1, "share minted");
        assertEq(vault.totalSupply(), 101, "supply 101");

        // Redeeming it returns the deposit: 1 * 1010e18 / 101 = 10e18.
        uint256 out = vault.redeem(1);
        assertEq(out, 10 ether, "fair redeem");
        assertEq(asset.balanceOf(address(this)), 10 ether, "deposit returned");
        assertEq(vault.totalSupply(), 100, "supply back to 100");

        // 25e18 is 2.5 shares: 2 are minted (rounding up would have minted 3).
        asset.mint(address(this), 15 ether);
        vault.processQueuedDeposit(address(this), 25 ether);
        assertEq(vault.lastShares(), 2, "2.5 shares round down to 2");
        assertEq(vault.balanceOf(address(this)), 2, "2 shares held");
    }
}
