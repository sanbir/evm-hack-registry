// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GovernanceHYBR.deposit
// calls calculateShares(amount) before deposit_for / create_lock, so the deposit is
// priced at the share ratio that held before it reached the escrow. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.sol";

// Patch verification for finding 63707 (Hybra GovernanceHYBR: shares calculated after
// the deposit has already raised totalAssets).
// The control (Alice is under-minted on the original code) is the PoC's own test,
// test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi_exp.sol.
//
// Run offline: forge test --offline -vv
contract HybraSharesOrderPatchTest is Test {
    /// Same run, patched vault: Alice's 100 HYBR now mints 100 gHYBR, so the run's
    /// check that she was under-minted fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 hybr = e.hybr();
        GovernanceHYBR g = e.gHybr();
        Depositor alice = e.alice();

        vm.expectRevert(bytes("alice under-minted"));
        e.run();

        // Rolled back: nothing deposited, nothing minted.
        assertEq(g.totalSupply(), 0, "no shares after revert");
        assertEq(g.totalAssets(), 0, "no assets after revert");

        // The same two deposits on the same contracts, step by step: Bob (this test,
        // standing in for the Exploit) and then Alice, 100 HYBR each.
        hybr.mint(address(this), 100e18);
        hybr.mint(address(alice), 100e18);
        hybr.approve(address(g), 100e18);
        g.deposit(100e18, address(this));
        alice.approve(hybr, address(g), 100e18);
        alice.deposit(g, 100e18);

        uint256 bobShares = g.balanceOf(address(this));
        uint256 aliceShares = g.balanceOf(address(alice));
        assertEq(bobShares, 100e18, "bob 1:1");
        assertEq(aliceShares, 100e18, "alice also 1:1, not 50");
        assertEq(g.totalAssets(), 200e18, "both deposits locked");
        assertEq(g.totalSupply(), 200e18, "supply matches assets");
        uint256 aliceAssets = (aliceShares * g.totalAssets()) / g.totalSupply();
        assertEq(aliceAssets, 100e18, "alice's claim equals her deposit");
        console2.log("patched alice shares", aliceShares);
        console2.log("patched alice claim on assets", aliceAssets);
    }

    /// The patched deposit still prices correctly when the escrow has grown from
    /// rewards: after 100 HYBR of compounded rewards on a 100/100 vault the share
    /// price is 2 HYBR, a new 100 HYBR deposit mints 50 gHYBR, and nobody's claim
    /// is diluted.
    function test_patched_depositPricesAtPreDepositRatio() public {
        MockERC20 hybr = new MockERC20("HYBR", "HYBR");
        MockVotingEscrow ve = new MockVotingEscrow(hybr);
        GovernanceHYBR g = new GovernanceHYBR(hybr, ve);
        Depositor bob = new Depositor();
        Depositor carol = new Depositor();

        // First deposit: 1:1, opens the veNFT.
        hybr.mint(address(bob), 100e18);
        bob.approve(hybr, address(g), 100e18);
        bob.deposit(g, 100e18);
        assertEq(g.balanceOf(address(bob)), 100e18, "first deposit 1:1");
        assertEq(g.totalAssets(), 100e18, "assets 100");

        // Rewards compound into the vault's veNFT (no new shares).
        hybr.mint(address(this), 100e18);
        hybr.approve(address(ve), 100e18);
        ve.deposit_for(g.veTokenId(), 100e18);
        assertEq(g.totalAssets(), 200e18, "assets 200 after rewards");
        assertEq(g.calculateShares(100e18), 50e18, "quote: 100 HYBR = 50 shares at price 2");

        // Carol deposits 100 HYBR: she gets the quoted 50 shares (the vulnerable order
        // would have priced her against 300 assets and minted 33.3).
        hybr.mint(address(carol), 100e18);
        carol.approve(hybr, address(g), 100e18);
        carol.deposit(g, 100e18);
        assertEq(g.balanceOf(address(carol)), 50e18, "carol 50 shares");
        assertEq(g.totalAssets(), 300e18, "assets 300");
        assertEq(g.totalSupply(), 150e18, "supply 150");

        uint256 carolClaim = (g.balanceOf(address(carol)) * g.totalAssets()) / g.totalSupply();
        uint256 bobClaim = (g.balanceOf(address(bob)) * g.totalAssets()) / g.totalSupply();
        assertEq(carolClaim, 100e18, "carol's claim equals her deposit");
        assertEq(bobClaim, 200e18, "bob keeps his deposit plus all rewards");
    }
}
