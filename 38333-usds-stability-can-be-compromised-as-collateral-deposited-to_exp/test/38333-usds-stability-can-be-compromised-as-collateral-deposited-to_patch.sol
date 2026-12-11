// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SmartVaultV4.liquidate also
// transfers every hypervisor (Gamma) share balance the vault holds to the protocol, as
// The Standard shipped in commit c6af5d2. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/38333-usds-stability-can-be-compromised-as-collateral-deposited-to.sol";

// Patch verification for finding 38333 (liquidate skips Gamma hypervisor collateral).
// The control (the liquidation seizes 0 shares on the original code) is the PoC's own test,
// test/38333-usds-stability-can-be-compromised-as-collateral-deposited-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38333PatchTest is Test {
    uint256 internal constant GAMMA = 1000 ether;
    uint256 internal constant DEBT = 1800 ether;

    /// Same run, patched vault: liquidate seizes the 1000e18 hypervisor shares, so the
    /// exploit's check that nothing was seized fails and the whole run is rolled back.
    /// Replaying the same position step by step shows the treasury gets the shares and
    /// the borrower cannot pull the 1000 WETH back out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SmartVaultV4 vault = e.vault();
        MockERC20 weth = e.weth();

        vm.expectRevert(bytes("seized the gamma shares"));
        e.run();

        assertEq(weth.balanceOf(address(e)), 0, "borrower holds no WETH");
        assertEq(e.usds().balanceOf(address(e)), 0, "borrower holds no USDs");
        assertEq(vault.minted(), 0, "nothing minted");
        assertFalse(vault.liquidated(), "run rolled back");

        // The same position, built step by step against the patched vault.
        System s = new System(address(this));
        s.weth().mint(address(this), GAMMA);
        s.weth().transfer(address(s.vault()), GAMMA);
        s.vault().depositYield(bytes32("WETH"), 0);
        s.vault().mint(address(this), DEBT);
        s.router().setPrice(1 ether);
        assertTrue(s.vault().undercollateralised(), "underwater");

        s.router().liquidateVault();

        assertEq(s.hyp().balanceOf(address(s.sink())), GAMMA, "protocol seized the 1000e18 shares");
        assertEq(s.hyp().balanceOf(address(s.vault())), 0, "no Gamma position left on the vault");
        assertEq(s.vault().minted(), 0, "debt wiped");
        assertTrue(s.vault().liquidated(), "liquidated");

        // The borrower's exit path from the exploit now yields nothing.
        s.vault().withdrawYield(address(s.hyp()), bytes32("WETH"));
        assertEq(s.weth().balanceOf(address(s.vault())), 0, "withdrawYield returns 0 WETH");
        SmartVaultV4 pv = s.vault(); // fetch before expectRevert: it applies to the next call
        vm.expectRevert(); // the vault holds no WETH to remove
        pv.removeCollateral(bytes32("WETH"), GAMMA, address(this));
        assertEq(s.weth().balanceOf(address(this)), 0, "borrower kept 0 WETH");
        assertEq(s.weth().balanceOf(address(s.hyp())), GAMMA, "1000 WETH still backs the seized shares");

        console2.log("patched: shares seized", s.hyp().balanceOf(address(s.sink())));
        console2.log("patched: shares left on vault", s.hyp().balanceOf(address(s.vault())));
        console2.log("patched: borrower WETH", s.weth().balanceOf(address(this)));
    }

    /// Liquidation of mixed collateral: free WETH and Gamma shares both go to the protocol.
    function test_patched_liquidationSeizesFreeAndGammaCollateral() public {
        System s = new System(address(this));
        s.weth().mint(address(this), 1500 ether);
        s.weth().transfer(address(s.vault()), GAMMA);
        s.vault().depositYield(bytes32("WETH"), 0);
        s.weth().transfer(address(s.vault()), 500 ether); // stays as free WETH
        assertEq(s.vault().collateralUsd(), 3000 ether, "1500 WETH at $2");
        s.vault().mint(address(this), 2000 ether);

        s.router().setPrice(1 ether);
        assertTrue(s.vault().undercollateralised(), "1500 USD of collateral against 2000 debt");
        s.router().liquidateVault();

        assertEq(s.weth().balanceOf(address(s.sink())), 500 ether, "free WETH seized");
        assertEq(s.hyp().balanceOf(address(s.sink())), GAMMA, "Gamma shares seized");
        assertEq(s.weth().balanceOf(address(s.vault())), 0, "vault WETH empty");
        assertEq(s.hyp().balanceOf(address(s.vault())), 0, "vault shares empty");
    }

    /// Honest borrower: a healthy Gamma-backed vault cannot be liquidated, and the owner can
    /// still leave the yield position and remove collateral while the debt stays covered.
    function test_patched_healthyVaultStillWorks() public {
        System s = new System(address(this));
        s.weth().mint(address(this), GAMMA);
        s.weth().transfer(address(s.vault()), GAMMA);
        s.vault().depositYield(bytes32("WETH"), 0);
        s.vault().mint(address(this), 500 ether);
        assertEq(s.vault().collateralUsd(), 2000 ether, "1000 WETH at $2 via Gamma");

        Router router = s.router(); // fetch before expectRevert: it applies to the next call
        vm.expectRevert(SmartVaultV4.NotUndercollateralised.selector);
        router.liquidateVault();
        assertEq(s.hyp().balanceOf(address(s.vault())), GAMMA, "healthy vault keeps its shares");

        s.vault().withdrawYield(address(s.hyp()), bytes32("WETH"));
        assertEq(s.weth().balanceOf(address(s.vault())), GAMMA, "WETH back on the vault");
        s.vault().removeCollateral(bytes32("WETH"), 400 ether, address(this));
        assertEq(s.weth().balanceOf(address(this)), 400 ether, "owner removed 400 WETH");
        assertEq(s.vault().minted(), 500 ether, "debt unchanged");
        assertFalse(s.vault().undercollateralised(), "still healthy");
    }
}
