// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVault._increaseBalance
// prices the shares with convertToShares and mints them BEFORE adding the deposit to
// totalAssets, the order Karak shipped after the Pashov review. The helper increaseBalanceFixed
// (not used by run()) now calls the fixed _increaseBalance instead of repeating it. Everything
// else, including the Exploit and the run it performs, is the vulnerable file's code.
import "../patch/src/test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho.sol";

// Patch verification for finding 38492 (Karak NativeVault._increaseBalance mints too few shares).
// The control (the mispricing happens on the original code) is the PoC's own test,
// test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38492PatchTest is Test {
    /// Same run, patched vault: Alice's 32 ETH mints 32 shares, so the exploit's check that
    /// she got only 16 fails and the whole run (deposit, redeem, profit) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NativeVault vault = e.vault();
        Asset asset = e.asset();
        Alice alice = e.alice();

        vm.expectRevert(bytes("alice got 16 shares"));
        e.run();

        // Nothing moved: no profit, no principal parked, Alice keeps her 32 ETH.
        assertEq(asset.balanceOf(address(e)), 0, "no profit for the shareholder");
        assertEq(asset.balanceOf(address(e.sink())), 0, "no principal parked");
        assertEq(asset.balanceOf(address(alice)), 32 ether, "alice keeps her ETH");
        assertEq(vault.totalAssets(), 32 ether, "vault unchanged");

        // The same deposit, made on its own, is now priced at the pre-deposit 1:1 rate.
        alice.deposit(32 ether);
        assertEq(vault.balanceOf(address(alice)), 32 ether, "alice minted 32 shares");
        assertEq(vault.totalAssets(), 64 ether, "assets 64");
        assertEq(vault.totalSupply(), 64 ether, "supply 64");

        // The existing shareholder redeems exactly its principal; Alice's shares are worth 32 ETH.
        vm.prank(address(e));
        uint256 got = vault.redeem(32 ether);
        assertEq(got, 32 ether, "shareholder gets only its 32 ETH");
        assertEq(vault.previewRedeem(vault.balanceOf(address(alice))), 32 ether, "alice whole");
        console2.log("patched: alice shares", vault.balanceOf(address(alice)));
        console2.log("patched: shareholder redeemed", got);
    }

    /// The patched deposit path still works: the first deposit into an empty vault mints 1:1,
    /// a later deposit at a non-1:1 rate gets shares at the pre-deposit price, and the
    /// maxDeposit guard still applies to the post-deposit total.
    function test_patched_depositsMintAtPreDepositPrice() public {
        Asset asset = new Asset();
        NativeVault vault = new NativeVault(asset);
        Alice alice = new Alice(vault, asset);
        asset.mint(address(alice), 1000 ether);
        alice.approve();

        alice.deposit(10 ether);
        assertEq(vault.balanceOf(address(alice)), 10 ether, "empty vault mints 1:1");
        assertEq(vault.totalAssets(), 10 ether, "assets 10");

        // Simulate a gain: 10 ETH of assets now back 5 shares (rate 2 ETH per share).
        vm.prank(address(alice));
        vault.redeem(5 ether);
        asset.mint(address(vault), 5 ether);
        vm.store(address(vault), bytes32(uint256(1)), bytes32(uint256(10 ether))); // totalAssets slot
        assertEq(vault.totalAssets(), 10 ether, "assets 10");
        assertEq(vault.totalSupply(), 5 ether, "supply 5");

        alice.deposit(20 ether);
        assertEq(vault.balanceOf(address(alice)), 15 ether, "20 ETH at 2 ETH/share = 10 new shares");
        assertEq(vault.totalAssets(), 30 ether, "assets 30");
        assertEq(vault.previewRedeem(15 ether), 30 ether, "all shares redeem for all assets");
        assertEq(vault.ownerToNode(address(alice)), 30 ether, "node balance tracks deposits");

        vm.expectRevert(NativeVault.DepositMoreThanMax.selector);
        alice.deposit(971 ether);

        // increaseBalanceFixed now routes through the same patched code: 4 ETH at 2 ETH/share = 2 shares.
        alice.depositFixed(4 ether);
        assertEq(vault.balanceOf(address(alice)), 17 ether, "depositFixed mints at the same price");
        assertEq(vault.totalAssets(), 34 ether, "assets 34");
    }
}
