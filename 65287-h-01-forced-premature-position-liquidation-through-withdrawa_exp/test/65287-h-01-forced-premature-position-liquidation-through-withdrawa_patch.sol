// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PearVault.requestWithdrawal
// requires the asset value of the shares to fit in liquid cash instead of closing the
// position to raise the difference. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import {
    Asset,
    Exploit,
    PearVault
} from "../patch/src/test/65287-h-01-forced-premature-position-liquidation-through-withdrawa.sol";

// Patch verification for finding 65287 (a withdrawal larger than liquid cash closes the
// position). The control (the close happens on the original code) is the PoC's own test,
// test/65287-h-01-forced-premature-position-liquidation-through-withdrawa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65287PatchTest is Test {
    /// Same run, patched vault: the 100 ASSET withdrawal does not fit in the 50 liquid,
    /// so requestWithdrawal reverts and the position is never touched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PearVault vault = e.vault();
        Asset asset = e.asset();

        vm.expectRevert(bytes("liquidity"));
        e.run();

        // The run was rolled back: the position keeps its 200, no haircut, nothing paid.
        assertEq(vault.position(), 200 ether, "position untouched");
        assertEq(vault.loss(), 0, "no haircut");
        assertEq(vault.liquid(), 50 ether, "liquid unchanged");
        assertEq(asset.balanceOf(address(e)), 0, "withdrawer paid nothing");
        assertEq(asset.balanceOf(address(vault)), 0, "no close proceeds minted");

        // The same state the exploit builds: the 400-share request reverts on its own,
        // and the vault's books are unchanged.
        asset.mint(address(vault), 50 ether);
        vault.mintShares(address(this), 400 ether);
        vm.expectRevert(bytes("liquidity"));
        vault.requestWithdrawal(400 ether);
        assertEq(vault.position(), 200 ether, "still 200");
        assertEq(vault.balanceOf(address(this)), 400 ether, "shares kept");
        assertEq(asset.balanceOf(address(vault)), 50 ether, "cash kept");
    }

    /// A withdrawal that fits in liquid cash is paid in full at the fair share value,
    /// burns exactly the shares requested and leaves the position alone.
    function test_patched_withdrawalWithinLiquidityIsPaid() public {
        Asset asset = new Asset();
        PearVault vault = new PearVault(asset);
        asset.mint(address(vault), 50 ether);
        vault.mintShares(address(this), 400 ether);

        // 200 of 1,000 shares against total assets of 250 = 50 ASSET, exactly the liquid cash.
        vault.requestWithdrawal(200 ether);
        assertEq(asset.balanceOf(address(this)), 50 ether, "paid the fair 50");
        assertEq(vault.balanceOf(address(this)), 200 ether, "200 shares left");
        assertEq(vault.liquid(), 0, "liquid cash used");
        assertEq(vault.position(), 200 ether, "position untouched");
        assertEq(vault.loss(), 0, "no haircut");
        console2.log("paid (ASSET wei)", asset.balanceOf(address(this)));

        // A smaller withdrawal also works: 100 shares of 1,000 = 25 ASSET.
        Asset asset2 = new Asset();
        PearVault vault2 = new PearVault(asset2);
        asset2.mint(address(vault2), 50 ether);
        vault2.mintShares(address(this), 400 ether);
        vault2.requestWithdrawal(100 ether);
        assertEq(asset2.balanceOf(address(this)), 25 ether, "paid 25");
        assertEq(vault2.liquid(), 25 ether, "25 liquid left");
        assertEq(vault2.position(), 200 ether, "position untouched");

        // Holding more shares does not let a caller take more than they own.
        vm.expectRevert(bytes("shares"));
        vault2.requestWithdrawal(301 ether);
    }
}
