// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.deposit() applies both
// UniswapV2 protections the audit recommends — the first deposit locks MINIMUM_LIQUIDITY
// (1000) shares at address(0), and every deposit must mint a non-zero number of shares.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t.sol";

// Patch verification for finding 19124 (first vault depositor steals later deposits).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_exp.sol.
//
// Run offline: cd 19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_exp && forge test --offline -vv
contract FirstDepositorPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched Vault: the attacker's 1-wei first deposit cannot pay for the
    /// 1000 locked shares, so deposit() reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("INSUFFICIENT_FIRST_DEPOSIT"));
        e.run();

        // Nothing happened: no vault was left behind, no victim deposit, nothing reached the attacker.
        assertEq(e.vaultAddr(), address(0), "run fully rolled back");
        assertEq(e.aliceSharesMinted(), 0, "no victim deposit recorded");
        assertEq(e.attackerEoaStolen(), 0, "nothing stolen");
    }

    /// The same donation trick with a first deposit large enough to pass the new check
    /// (1001 wei -> 1 attacker share + 1000 locked shares) no longer pays: Alice is minted
    /// real shares, and the attacker's single share redeems a tiny slice of his own donation.
    function test_patched_inflationAttackLosesMoney() public {
        MiniToken token = new MiniToken("Underlying", "UND");
        Vault vault = new Vault(address(token));
        Actor alice = new Actor();

        uint256 seed = 1001;
        uint256 donation = 10 ether;
        token.mint(ATTACKER, seed + donation);
        token.mint(address(alice), 10 ether);

        vm.startPrank(ATTACKER);
        token.approve(address(vault), seed);
        uint256 attackerShares = vault.deposit(seed);
        token.transfer(address(vault), donation);
        vm.stopPrank();
        assertEq(attackerShares, 1, "attacker holds 1 share");
        assertEq(vault.balanceOf(address(0)), 1000, "1000 shares locked at address(0)");

        alice.approveToken(token, address(vault), 10 ether);
        uint256 aliceShares = alice.depositVault(vault, 10 ether);
        assertGt(aliceShares, 0, "victim is minted shares");

        vm.prank(ATTACKER);
        uint256 got = vault.withdraw(attackerShares);
        emit log_named_uint("attacker put in", seed + donation);
        emit log_named_uint("attacker got back", got);
        emit log_named_uint("alice shares", aliceShares);
        assertLt(got, (seed + donation) / 100, "attacker loses over 99% of what he put in");

        // Alice redeems her shares for all but a sliver of her deposit (the locked shares,
        // not the attacker, absorb the donation).
        uint256 aliceBefore = token.balanceOf(address(alice));
        vm.prank(address(alice));
        uint256 aliceOut = vault.withdraw(aliceShares);
        assertEq(token.balanceOf(address(alice)), aliceBefore + aliceOut, "alice paid");
        emit log_named_uint("alice redeemed", aliceOut);
        assertGe(aliceOut, 10 ether * 999 / 1000, "victim keeps at least 99.9% of her deposit");
    }

    /// Honest flow still works: first deposit mints amount - 1000 shares, a second deposit
    /// mints proportional shares, both withdraw their value, and a deposit that would round
    /// to zero shares reverts instead of being swallowed.
    function test_patched_depositsAndWithdrawalsStillWork() public {
        MiniToken token = new MiniToken("Underlying", "UND");
        Vault vault = new Vault(address(token));
        address bob = address(0xB0B);
        address carol = address(0xCA401);
        token.mint(bob, 100 ether);
        token.mint(carol, 50 ether);

        vm.startPrank(bob);
        token.approve(address(vault), type(uint256).max);
        uint256 bobShares = vault.deposit(100 ether);
        vm.stopPrank();
        assertEq(bobShares, 100 ether - 1000, "first deposit: amount - MINIMUM_LIQUIDITY");
        assertEq(vault.totalSupply(), 100 ether, "total supply includes the locked shares");

        vm.startPrank(carol);
        token.approve(address(vault), type(uint256).max);
        uint256 carolShares = vault.deposit(50 ether);
        vm.stopPrank();
        assertEq(carolShares, 50 ether, "second deposit: proportional shares");

        vm.prank(carol);
        assertEq(vault.withdraw(carolShares), 50 ether, "carol withdraws her deposit");
        vm.prank(bob);
        assertEq(vault.withdraw(bobShares), 100 ether - 1000, "bob withdraws all but the locked 1000 wei");
        assertEq(token.balanceOf(address(vault)), 1000, "only the locked 1000 wei stays in the vault");

        // A deposit that would mint 0 shares now reverts and keeps the depositor's tokens.
        Vault v2 = new Vault(address(token));
        vm.startPrank(carol);
        token.approve(address(v2), type(uint256).max);
        v2.deposit(2000); // 1000 shares to carol, 1000 locked
        token.transfer(address(v2), 1 ether); // inflate the share price
        uint256 carolBal = token.balanceOf(carol);
        vm.expectRevert(bytes("INSUFFICIENT_SHARES_MINTED"));
        v2.deposit(1);
        vm.stopPrank();
        assertEq(token.balanceOf(carol), carolBal, "rounded-to-zero deposit refused, tokens kept");
    }
}
