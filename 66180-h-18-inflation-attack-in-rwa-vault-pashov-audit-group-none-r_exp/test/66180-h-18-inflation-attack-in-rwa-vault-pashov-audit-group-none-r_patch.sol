// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RwaVault prices deposits and
// withdrawals with one virtual share and one virtual asset, and _deposit reverts with
// ZeroShares when a deposit would mint nothing. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66180-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.sol";

// Patch verification for finding 66180 (Pashov H-18, inflation attack in the RWA vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66180-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66180PatchTest is Test {
    /// Same attack, patched vault: the victim's 10000 crvUSD deposit would mint 0 shares,
    /// so it reverts with ZeroShares and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token asset = e.asset();
        address victim = address(e.victim());
        address adapter = address(e.adapter());

        vm.expectRevert(ZeroShares.selector);
        e.run();

        // The victim keeps the 10000 crvUSD and the attacker gained nothing.
        assertEq(asset.balanceOf(victim), 10_000 ether, "victim keeps 10000 crvUSD");
        assertEq(asset.balanceOf(address(e)), 1_000_000 ether + 1, "attacker holds only its own funds");
        assertEq(asset.balanceOf(adapter), 0, "nothing stuck in the adapter");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(e.vault().vaultToken().totalSupply(), 0, "no shares exist");
    }

    /// The patched vault still serves honest users at 1:1: deposits mint the deposited
    /// amount, later deposits mint pro rata, and withdrawals pay back exactly what went in.
    function test_patched_depositAndWithdrawStillWork() public {
        Token asset = new Token();
        VaultAdapter adapter = new VaultAdapter(asset);
        RwaVault vault = new RwaVault(asset, adapter);
        adapter.setVault(address(vault));
        Depositor bob = new Depositor(asset);
        asset.mint(address(this), 100 ether);
        asset.mint(address(bob), 50 ether);

        asset.approve(address(adapter), 100 ether);
        assertEq(vault.deposit(abi.encode(uint256(100 ether))), 100 ether, "first deposit 1:1");
        bob.depositInto(vault, 50 ether);
        assertEq(vault.vaultToken().balanceOf(address(bob)), 50 ether, "second deposit pro rata");
        assertEq(vault.vaultToken().totalSupply(), 150 ether, "supply");
        assertEq(vault.totalAssets(), 150 ether, "assets");

        assertEq(vault.withdraw(40 ether), 40 ether, "partial withdraw");
        assertEq(vault.withdraw(60 ether), 60 ether, "full exit");
        assertEq(asset.balanceOf(address(this)), 100 ether, "depositor got everything back");
        assertEq(vault.vaultToken().balanceOf(address(this)), 0, "shares burned");
        assertEq(vault.totalAssets(), 50 ether, "bob's 50 still backs his 50 shares");
    }

    /// The same 1 wei + 1000000 crvUSD donation against a 1500000 crvUSD deposit, which
    /// still mints shares. By the original formula the victim would get 1 share of 2 and
    /// the attacker would net about 250000 crvUSD. With the virtual share the victim gets 2
    /// shares and the donation is shared with the virtual share, so the attacker loses.
    function test_patched_largerDepositInflationUnprofitable() public {
        Token asset = new Token();
        VaultAdapter adapter = new VaultAdapter(asset);
        RwaVault vault = new RwaVault(asset, adapter);
        adapter.setVault(address(vault));
        Depositor victim = new Depositor(asset);
        uint256 donation = 1_000_000 ether;
        uint256 victimAmount = 1_500_000 ether;
        asset.mint(address(this), donation + 1);
        asset.mint(address(victim), victimAmount);

        asset.approve(address(adapter), 1);
        assertEq(vault.deposit(abi.encode(uint256(1))), 1, "attacker's 1 wei share");
        assertTrue(asset.transfer(address(adapter), donation), "donate");

        victim.depositInto(vault, victimAmount);
        assertEq(vault.vaultToken().balanceOf(address(victim)), 2, "victim minted 2 shares");

        uint256 attackerOut = vault.withdraw(1);
        assertLt(attackerOut, donation + 1, "attacker gets back less than it put in");
        uint256 attackerLoss = donation + 1 - attackerOut;
        console2.log("attacker out (wei)", attackerOut);
        console2.log("attacker loss (wei)", attackerLoss);
        console2.log("attacker loss (crvUSD)", attackerLoss / 1 ether);
    }
}
