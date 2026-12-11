// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.requestRedeem keeps one
// request per owner, and a repeat request replaces the previous one in totalRedemption, as
// Astrolab did by moving requests from req.byOperator to req.byOwner. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Vault, Exploit} from
    "../patch/src/test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho.sol";

// Patch verification for finding 58096 (Astrolab C-01, inflated redemption requests).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58096PatchTest is Test {
    address internal constant BOB = 0x2222222222222222222222222222222222222222;
    address internal constant OP1 = 0x3333333333333333333333333333333333333333;
    address internal constant OP2 = 0x4444444444444444444444444444444444444444;
    address internal constant OP3 = 0x5555555555555555555555555555555555555555;

    /// Same attack, patched Vault. The Exploit's own check that the queue was inflated to 300
    /// fails, so run() reverts. The same three requests replayed step by step leave the queue
    /// at 100, and Bob's withdraw pays him his 50.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("inflated"));
        exploit.run();

        // The same calls, one by one, so the vault state can be checked.
        Vault vault = new Vault();
        vault.mintShares(address(this), 100 ether);
        vault.mintShares(BOB, 100 ether);
        vault.requestRedeem(100 ether, OP1, address(this));
        vault.requestRedeem(100 ether, OP2, address(this));
        vault.requestRedeem(100 ether, OP3, address(this));
        assertEq(vault.totalRedemption(), 100 ether, "the same 100 shares are queued once");
        assertEq(vault.requested(address(this)), 100 ether, "one request for the owner");
        assertEq(vault.requested(OP1), 0, "nothing keyed by an operator");

        uint256 paid = vault.withdraw(BOB, 100 ether);
        assertEq(paid, 50 ether, "bob is paid 50");
        assertEq(vault.lastPaid(), 50 ether, "lastPaid 50");
        assertEq(vault.balanceOf(BOB), 0, "bob's shares are burned");
    }

    /// Honest users: an owner can raise or lower a pending request, and requests of
    /// different owners add up.
    function test_patched_requestsPerOwnerStillWork() public {
        Vault vault = new Vault();
        vault.mintShares(address(this), 100 ether);
        vault.mintShares(BOB, 100 ether);

        vault.requestRedeem(40 ether, address(this), address(this));
        assertEq(vault.totalRedemption(), 40 ether, "first request");
        vault.requestRedeem(100 ether, address(this), address(this));
        assertEq(vault.totalRedemption(), 100 ether, "raised request replaces the first");
        vault.requestRedeem(60 ether, OP1, address(this));
        assertEq(vault.totalRedemption(), 60 ether, "lowered request replaces it again");

        vm.prank(BOB);
        vault.requestRedeem(20 ether, BOB, BOB);
        assertEq(vault.totalRedemption(), 80 ether, "two owners' requests add up");
        assertEq(vault.requested(address(this)), 60 ether, "owner request");
        assertEq(vault.requested(BOB), 20 ether, "bob request");

        // A non-owner still cannot queue someone else's shares.
        vm.prank(OP2);
        vm.expectRevert();
        vault.requestRedeem(10 ether, OP2, BOB);

        // 120 of the 200 assets remain accounted: a 100-share withdraw pays 60.
        uint256 paid = vault.withdraw(BOB, 100 ether);
        assertEq(paid, 60 ether, "withdraw pays from the accounted assets");
    }
}
