// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultRouterBranch.getIndexTokenSwapRate
// divides by totalSupply * 10**decimalOffset instead of totalSupply + 10**decimalOffset, as the
// report recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede.sol";

// Patch verification for finding 49975 (Zaros VaultRouterBranch redeem quote adds the decimal
// offset to a 6-decimal supply). The control (redeem reverts and the 1800 collateral stays
// frozen on the original code) is the PoC's own test,
// test/49975-lps-will-not-recieve-their-full-amount-of-collateral-on-rede_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49975PatchTest is Test {
    uint256 internal constant SHARES_IN = 20 ether;
    uint256 internal constant VAULT_ASSETS = 1800 ether;
    uint256 internal constant SUPPLY = 1320e6;
    uint256 internal constant FAIR = 27272727272727272727;
    address internal constant LP = address(0xBEEF);

    /// Same run, patched router: the quote is the fair 27.27e18, which fits in the vault, so the
    /// exploit's check that the quote exceeds the vault fails and the run is rolled back. On the
    /// same state the LP's redeem then succeeds instead of freezing the collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VaultRouterBranch router = e.router();
        Collateral collateral = e.collateral();

        vm.expectRevert(bytes("quote exceeds the vault"));
        e.run();

        assertFalse(e.redeemReverted(), "no failed redeem recorded");
        assertEq(e.quoted(), 0, "run rolled back");

        // Rebuild the state the exploit sets up (1800 collateral in the router) and redeem the
        // report's 20e18 shares: the quote fits and the LP is paid.
        collateral.mint(address(router), VAULT_ASSETS);
        uint256 quoted = router.getIndexTokenSwapRate(SHARES_IN);
        assertEq(quoted, FAIR, "quote is 20 * 1800 / 1320");
        assertLe(quoted, VAULT_ASSETS, "quote fits in the vault");

        vm.prank(LP);
        uint256 paid = router.redeem(SHARES_IN);
        assertEq(paid, FAIR, "paid 27.27");
        assertEq(collateral.balanceOf(LP), FAIR, "LP received it");
        assertEq(collateral.balanceOf(address(router)), VAULT_ASSETS - FAIR, "rest stays for the other LPs");
        console2.log("patched quote / paid");
        console2.log(paid);
    }

    /// The patched router still prices redeems pro rata: a full-supply redeem quotes exactly the
    /// vault's assets, half the supply quotes half, and successive redeems pay out without
    /// exceeding what the router holds.
    function test_patched_redeemPaysProRataShare() public {
        Collateral collateral = new Collateral();
        IndexToken index = new IndexToken();
        VaultRouterBranch router = new VaultRouterBranch(index, collateral);
        index.mint(LP, SUPPLY);
        collateral.mint(address(router), VAULT_ASSETS);

        // Shares are in 18-decimal system units: the whole 1320e6 supply is 1320e18 shares.
        assertEq(router.getIndexTokenSwapRate(1320 ether), VAULT_ASSETS, "full supply = all assets");
        assertEq(router.getIndexTokenSwapRate(660 ether), VAULT_ASSETS / 2, "half supply = half the assets");
        assertEq(router.getIndexTokenSwapRate(0), 0, "zero shares = zero assets");

        address lp1 = address(0xA11CE);
        address lp2 = address(0xB0B);
        vm.prank(lp1);
        uint256 paid1 = router.redeem(660 ether);
        assertEq(paid1, 900 ether, "first LP gets half");
        assertEq(collateral.balanceOf(lp1), 900 ether, "lp1 balance");

        // The model's redeem does not burn shares, so the remaining 900 is now quoted over the
        // same supply: 330e18 shares of 1320e18 get a quarter of the 900 left.
        vm.prank(lp2);
        uint256 paid2 = router.redeem(330 ether);
        assertEq(paid2, 225 ether, "quarter of the remaining 900");
        assertEq(collateral.balanceOf(address(router)), VAULT_ASSETS - 900 ether - 225 ether, "router keeps the rest");
    }
}
