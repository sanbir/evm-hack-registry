// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SecuritizeVault._convertToShares
// and _convertToAssets scale by the NAV rate's own factor (1e6, the 6-decimal liquidation
// token) instead of 10**decimals(), so shares come out in the share token's 18 decimals.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non.sol";

// Patch verification for finding 64245 (SecuritizeVault share token in wrong decimals).
// The control (1000 assets mint 1e9 shares on the original code) is the PoC's own test,
// test/64245-securitizevaults-share-token-is-in-wrong-decimals-cyfrin-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64245PatchTest is Test {
    /// Same run, patched vault: the 1000e18 deposit mints 1000e18 shares, so the exploit's
    /// check that it got the dust amount (1e9) fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SecuritizeVault vault = e.vault();
        Asset asset = e.asset();

        vm.expectRevert(bytes("shares"));
        e.run();

        // Rolled back: no dust shares booked, the depositor still holds its 1000 assets.
        assertEq(vault.totalSupply(), 0, "no shares minted");
        assertEq(vault.balanceOf(address(e)), 0, "no dust balance");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing locked in the vault");
        assertEq(asset.balanceOf(address(e)), 1000 ether, "depositor keeps its assets");

        // The same deposit, made directly, now mints 18-decimal shares.
        e.nav().setRate(1e6);
        asset.mint(address(this), 1000 ether);
        asset.approve(address(vault), 1000 ether);
        uint256 shares = vault.deposit(1000 ether, address(this));
        assertEq(vault.decimals(), 18, "decimals unchanged");
        assertEq(shares, 1000 ether, "1000 whole shares");
        uint256 priced = shares * 1e18 / (10 ** vault.decimals());
        assertEq(priced, 1000 ether, "an 18-decimal integrator prices 1000e18");
        console2.log("patched shares for 1000e18 assets", shares);
    }

    /// The patched vault still works: shares match the NAV-rate value of the deposit, a
    /// later depositor gets a proportional amount, and the share-to-asset conversion
    /// returns what was deposited.
    function test_patched_depositsMintShareDecimalsAndConvertBack() public {
        Asset asset = new Asset();
        NavProvider nav = new NavProvider();
        SecuritizeVault vault = new SecuritizeVault(asset, nav);
        nav.setRate(1e6); // 1.0 in liquidation-token decimals

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        asset.mint(alice, 1000 ether);
        asset.mint(bob, 500 ether);

        vm.startPrank(alice);
        asset.approve(address(vault), type(uint256).max);
        assertEq(vault.deposit(1000 ether, alice), 1000 ether, "alice: 1000 shares");
        vm.stopPrank();

        vm.startPrank(bob);
        asset.approve(address(vault), type(uint256).max);
        assertEq(vault.deposit(500 ether, bob), 500 ether, "bob: 500 shares");
        vm.stopPrank();

        assertEq(vault.totalSupply(), 1500 ether, "supply");
        assertEq(vault.totalAssets(), 1500 ether, "assets");
        assertEq(asset.balanceOf(address(vault)), 1500 ether, "vault holds the deposits");
        assertEq(vault._convertToAssets(1000 ether), 1000 ether, "alice's shares convert back");
        assertEq(vault._convertToAssets(500 ether), 500 ether, "bob's shares convert back");

        // Same result as the PoC's own reference conversion.
        assertEq(vault.convertToSharesFixed(1000 ether), 1000 ether, "matches the reference");

        // A higher NAV (1.05) gives more shares per asset, still in 18 decimals.
        Asset asset2 = new Asset();
        NavProvider nav2 = new NavProvider();
        SecuritizeVault vault2 = new SecuritizeVault(asset2, nav2);
        nav2.setRate(1_050_000);
        asset2.mint(address(this), 100 ether);
        asset2.approve(address(vault2), type(uint256).max);
        assertEq(vault2.deposit(100 ether, address(this)), 105 ether, "100 assets at 1.05 = 105 shares");
        assertEq(vault2._convertToAssets(105 ether), 100 ether, "105 shares convert back to 100 assets");
    }
}
