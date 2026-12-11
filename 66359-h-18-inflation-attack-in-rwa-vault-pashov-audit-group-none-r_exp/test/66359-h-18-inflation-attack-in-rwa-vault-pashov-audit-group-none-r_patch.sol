// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RWAVault.depositAsset and
// RWAVault.redeem price shares with virtual shares (VIRTUAL_SHARES = 1e3) and one
// virtual asset, OpenZeppelin's ERC-4626 inflation defense. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.sol";

// Patch verification for finding 66359 (Regnum Aurum H-18, inflation attack in the RWA vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66359PatchTest is Test {
    /// Same attack, patched vault: the victim's 1000 ether deposit mints 1999 shares
    /// instead of 0, so run()'s own check reverts and nothing is extracted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        RWAVault vault = e.vault();

        vm.expectRevert(bytes("victim shares"));
        e.run();

        assertEq(token.balanceOf(address(e.sink())), 0, "nothing extracted");
        assertEq(token.balanceOf(address(e.adapter())), 0, "adapter holds nothing");
        assertEq(vault.shares(address(e.victim())), 0, "no shares booked");
        assertEq(vault.supply(), 0, "no supply");
    }

    /// The whole donation sequence, run step by step against the patched vault (run()
    /// stops at its first check): the victim is minted shares worth almost all of its
    /// deposit, and the attacker loses about half of the donation to the virtual shares.
    function test_patched_donationNoLongerSteals() public {
        ERC20 token = new ERC20("iRAAC", 18);
        VaultAdapter adapter = new VaultAdapter(token);
        RWAVault vault = new RWAVault(token, adapter);
        Victim victim = new Victim();
        token.mint(address(this), 1000 ether + 1);
        token.mint(address(victim), 1000 ether);
        uint256 start = token.balanceOf(address(this));

        token.approve(address(adapter), 1);
        uint256 attackerShares = vault.depositAsset(1, address(this));
        token.transfer(address(adapter), 1000 ether);
        victim.deposit(vault, token, adapter, 1000 ether);
        uint256 victimShares = vault.shares(address(victim));
        uint256 attackerOut = vault.redeem(attackerShares, address(this));
        uint256 end = token.balanceOf(address(this));
        vm.prank(address(victim));
        uint256 victimOut = vault.redeem(victimShares, address(victim));

        emit log_named_uint("attacker shares for 1 wei", attackerShares);
        emit log_named_uint("victim shares for 1000 ether", victimShares);
        emit log_named_uint("attacker redeems (wei)", attackerOut);
        emit log_named_uint("attacker loss (wei)", start - end);
        emit log_named_uint("victim redeems (wei)", victimOut);

        assertEq(attackerShares, 1000, "1 wei mints 1000 shares");
        assertEq(victimShares, 1999, "victim is minted shares, not 0");
        assertLt(end, start - 499 ether, "attacker loses about half the donation");
        assertGt(victimOut, 999.7 ether, "victim gets back almost all of its 1000 ether");
    }

    /// Honest users: deposits mint in proportion and redemptions round-trip (rounding favors the vault).
    function test_patched_depositRedeemRoundTrip() public {
        ERC20 token = new ERC20("iRAAC", 18);
        VaultAdapter adapter = new VaultAdapter(token);
        RWAVault vault = new RWAVault(token, adapter);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 100 ether);
        token.mint(bob, 250 ether);

        vm.startPrank(alice);
        token.approve(address(adapter), 100 ether);
        uint256 aliceShares = vault.depositAsset(100 ether, alice);
        vm.stopPrank();
        vm.startPrank(bob);
        token.approve(address(adapter), 250 ether);
        uint256 bobShares = vault.depositAsset(250 ether, bob);
        vm.stopPrank();

        assertEq(aliceShares, 100 ether * 1000, "first deposit: 1000 shares per wei");
        assertApproxEqAbs(bobShares, 250 ether * 1000, 2500, "second deposit at the same price");
        assertEq(vault.totalAssets(), 350 ether, "vault holds both deposits");

        vm.prank(alice);
        uint256 aliceOut = vault.redeem(aliceShares, alice);
        vm.prank(bob);
        uint256 bobOut = vault.redeem(bobShares, bob);

        assertApproxEqAbs(aliceOut, 100 ether, 1, "alice gets her deposit back");
        assertApproxEqAbs(bobOut, 250 ether, 1, "bob gets his deposit back");
        assertLe(aliceOut + bobOut, 350 ether, "never pays out more than it holds");
        assertEq(vault.supply(), 0, "all shares burned");
    }
}
