// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardVault.trackPurchase
// only accepts purchase reports from the memecoin itself, so a caller can no longer
// register its own manufactured balance as a "purchase". Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, RewardVault, MiniERC20, IERC20} from "../patch/src/test/2026-07-ProjektRewardVault.sol";

// Patch verification for the Projekt reward-vault drain (fake-purchase allocation).
// The control (the attack drains 301.70468 ETH on the original code) is the PoC's own
// test, test/2026-07-ProjektRewardVault_exp.sol.
//
// Run offline: forge test --offline -vv
contract ProjektRewardVaultPatchTest is Test {
    uint256 internal constant POOL = 400662320000000000000; // 400.66232 ETH reward pool

    /// Same attack, patched vault: the exploit's own trackPurchase call reverts, so no
    /// allocation is booked and massWithdraw is never reached.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardVault vault = e.vault();
        MiniERC20 weth = e.weth();
        assertEq(weth.balanceOf(address(vault)), POOL, "setup: reward pool funded");

        vm.expectRevert(bytes("only token"));
        e.run();

        // The reward pool is untouched and the attacker has nothing.
        assertEq(weth.balanceOf(address(vault)), POOL, "reward pool intact");
        assertEq(weth.balanceOf(address(e)), 0, "attacker got no WETH");
        assertEq(vault.allocation(address(e)), 0, "no allocation booked");
        assertEq(e.profit(), 0, "no profit");

        // Calling the vault directly (not through the exploit) is refused the same way.
        e.memecoin().mint(address(this), 301704680000000000000);
        vm.expectRevert(bytes("only token"));
        vault.trackPurchase(address(this));
        assertEq(vault.allocation(address(this)), 0, "no self-reported purchase");
    }

    /// A purchase reported by the token still books the buyer's allocation, and the
    /// buyer is paid exactly that amount; a second report only credits the new delta.
    function test_patched_tokenReportedPurchasePaysOut() public {
        MiniERC20 weth = new MiniERC20("Wrapped Ether", "WETH");
        MiniERC20 memecoin = new MiniERC20("Projekt Memecoin", "GREEN");
        RewardVault vault = new RewardVault(IERC20(address(weth)), IERC20(address(memecoin)));
        weth.mint(address(vault), POOL);

        address buyer = address(0xB0B);
        memecoin.mint(buyer, 5 ether); // the buyer's purchase

        vm.prank(address(memecoin)); // the token's purchase path reports the buy
        vault.trackPurchase(buyer);
        assertEq(vault.allocation(buyer), 5 ether, "allocation booked");
        assertEq(vault.lastSeen(buyer), 5 ether, "balance snapshot");

        memecoin.mint(buyer, 2 ether); // a second purchase
        vm.prank(address(memecoin));
        vault.trackPurchase(buyer);
        assertEq(vault.allocation(buyer), 7 ether, "only the new delta is added");

        vm.prank(buyer);
        vault.massWithdraw();
        assertEq(weth.balanceOf(buyer), 7 ether, "buyer paid its allocation");
        assertEq(weth.balanceOf(address(vault)), POOL - 7 ether, "pool pays exactly that");
        assertEq(vault.allocation(buyer), 0, "allocation cleared");
    }
}
