// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Autopool.withdraw
// recoups an unsynced positive price move after withdrawBaseAsset, the fix
// Tokemak shipped in commit 72a9482. Everything else is the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire.sol";

// Patch verification for finding 53521 (TOKE-28).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_exp.sol.
//
// Run offline: forge test --offline -vv
contract Toke28PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched Autopool: recoup consumes the stale 100 ether fill,
    /// withdraw reverts, and the destination vault keeps the 200 ether.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.expectRevert(bytes("too few assets"));
        exp.run();

        // run() deploys inside the attack call, so a revert leaves no vault.
        // Repeat the same seed and withdraw on freshly deployed patched contracts
        // so the harm assertion can read balances after the revert.
        ERC20Mini eth = new ERC20Mini("WETH");
        DestinationVault dest = new DestinationVault(eth);
        Autopool pool = new Autopool(eth, dest);
        eth.mint(address(dest), 200 ether);
        pool.seed(address(this), 100 ether);

        vm.expectRevert(bytes("too few assets"));
        pool.withdraw(100 ether);

        assertEq(eth.balanceOf(SINK), 0, "skim rolled back");
        assertEq(dest.lastSkim(), 0, "no skim recorded");
        assertEq(eth.balanceOf(address(dest)), 200 ether, "vault keeps 200 ether");
        assertEq(dest.sharesA(), 100 ether, "dvA was not burned");
        assertEq(pool.shares(address(this)), 100 ether, "withdrawer shares restored");
        assertEq(eth.balanceOf(address(this)), 0, "withdrawer received nothing");
    }

    /// After a debt report the cached price matches the live price, recoup is 0,
    /// and an honest withdraw pays the requested assets with no skim.
    function test_patched_withdrawAfterDebtReportPaysAssets() public {
        ERC20Mini eth = new ERC20Mini("WETH");
        DestinationVault dest = new DestinationVault(eth);
        Autopool pool = new Autopool(eth, dest);
        eth.mint(address(dest), 200 ether);
        pool.seed(address(this), 100 ether);

        // cachedPrice is slot 1. 2 ether models updateDebtReport after A doubles.
        vm.store(address(dest), bytes32(uint256(1)), bytes32(uint256(2 ether)));
        assertEq(dest.cachedPrice(), 2 ether, "debt report synced");

        uint256 got = pool.withdraw(100 ether);
        assertEq(got, 100 ether, "withdrawer paid 100 ether");
        assertEq(eth.balanceOf(address(this)), 100 ether, "assets received");
        assertEq(eth.balanceOf(SINK), 0, "no skim");
        assertEq(dest.lastSkim(), 0, "skim stays 0");
        assertEq(dest.sharesA(), 50 ether, "50 dvA burned at the synced 2 ether price");
        assertEq(eth.balanceOf(address(dest)), 100 ether, "remaining dvA value stays in the vault");
        assertEq(pool.shares(address(this)), 0, "shares burned");
    }
}
