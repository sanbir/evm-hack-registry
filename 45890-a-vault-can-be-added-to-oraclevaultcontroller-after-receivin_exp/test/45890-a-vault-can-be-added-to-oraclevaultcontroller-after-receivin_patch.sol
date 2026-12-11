// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleVaultController.addVault
// reverts unless the vault holds no assets, as Zokyo's recommendation asks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin.sol";

// Patch verification for finding 45890 (Vaultcraft OracleVaultController.addVault prices a
// non-empty vault at 1e18).
// The control (the late addVault mints 100 shares and the depositor redeems 150) is the
// PoC's own test, test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45890PatchTest is Test {
    address internal constant EARLY_DEPOSITOR = address(0xBEEF);

    /// Same run, patched controller: addVault refuses the vault that already holds
    /// 200 assets, so no 1e18 price is written and the over-mint never happens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        ERC4626 vault = e.vault();
        Oracle oracle = e.oracle();
        OracleVaultController controller = e.controller();
        assertEq(vault.totalAssets(), 200e18, "setup: vault seeded before addVault");
        assertEq(vault.totalShares(), 100e18, "setup: 100 shares");

        vm.expectRevert(bytes("vault not empty"));
        e.run();

        // Nothing moved: the depositor keeps its 100 assets, the early depositor's
        // 100 shares still claim all 200 assets, and no price was recorded.
        assertEq(asset.balanceOf(address(e)), 100e18, "depositor kept 100, gained nothing");
        assertEq(e.received(), 0, "nothing redeemed");
        assertEq(asset.balanceOf(address(vault)), 200e18, "vault keeps 200 assets");
        assertEq(vault.totalAssets(), 200e18, "totalAssets unchanged");
        assertEq(vault.totalShares(), 100e18, "totalShares unchanged");
        assertEq(vault.sharesOf(EARLY_DEPOSITOR), 100e18, "early depositor shares intact");
        assertEq(oracle.prices(address(vault)), 0, "no 1e18 price written");
        assertEq(controller.highWaterMarks(address(vault)), 0, "no watermark written");
        console2.log("depositor balance after blocked run", asset.balanceOf(address(e)));
        console2.log("vault assets after blocked run", vault.totalAssets());
    }

    /// The intended flow still works: the owner adds an empty vault, the 1e18 start
    /// price is recorded, and deposits and redemptions are fair at that price.
    function test_patched_addEmptyVaultThenDeposit() public {
        Asset asset = new Asset();
        ERC4626 vault = new ERC4626(asset);
        Oracle oracle = new Oracle();
        OracleVaultController controller = new OracleVaultController(oracle);
        vault.setOracle(address(oracle));

        controller.addVault(address(vault));
        assertEq(oracle.prices(address(vault)), 1e18, "start price 1e18");
        assertEq(controller.highWaterMarks(address(vault)), 1e18, "watermark 1e18");

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        asset.mint(alice, 100e18);
        asset.mint(bob, 40e18);

        vm.prank(alice);
        assertEq(vault.deposit(100e18), 100e18, "alice mints 100 shares at 1:1");
        vm.prank(bob);
        assertEq(vault.deposit(40e18), 40e18, "bob mints 40 shares at 1:1");

        vm.prank(bob);
        assertEq(vault.redeem(40e18), 40e18, "bob redeems exactly what he put in");
        vm.prank(alice);
        assertEq(vault.redeem(100e18), 100e18, "alice redeems exactly what she put in");
        assertEq(asset.balanceOf(alice), 100e18, "alice whole");
        assertEq(asset.balanceOf(bob), 40e18, "bob whole");
        assertEq(vault.totalAssets(), 0, "vault empty again");
    }

    /// The owner check is unchanged: only the owner can add a vault, empty or not.
    function test_patched_onlyOwnerCanAdd() public {
        Asset asset = new Asset();
        ERC4626 vault = new ERC4626(asset);
        OracleVaultController controller = new OracleVaultController(new Oracle());

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("owner"));
        controller.addVault(address(vault));
    }
}
