// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Hook's onlyVault modifier always
// requires msg.sender == vault, which is what the audit's recommended `onlyVault` on
// onAfterRemoveLiquidity does. Everything else is byte-for-byte the vulnerable file,
// including the Exploit, its deployment (onlyFromVault = false) and the attack it runs.
import "../patch/src/test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui.sol";

// Patch verification for finding 49676 (onAfterRemoveLiquidity has no onlyVault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49676PatchTest is Test {
    address constant VAULT = address(0xCAFE);
    uint256 constant PER = 10_000 ether;

    /// Same attack, patched hook: the outsider's onAfterRemoveLiquidity call reverts in
    /// onlyVault, so Exploit.run() stops at require(wiped, "wipe") and nothing is deleted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Hook hook = exploit.hook();
        BPT token = exploit.token();
        Bob bob = exploit.bob();

        vm.expectRevert(bytes("wipe"));
        exploit.run();

        // The whole run() is rolled back: no deposit was wiped (none was made either),
        // and the attacker recorded no wipe or lock.
        assertEq(hook.feeLength(address(bob)), 0, "no rows created or removed");
        assertEq(token.balanceOf(address(hook)), 0, "nothing stuck in the hook");
        assertEq(exploit.wipedTo(), 0, "attacker recorded nothing");
        assertFalse(exploit.removeReverted(), "attacker recorded nothing");
        assertEq(exploit.locked(), 0, "attacker recorded nothing");
    }

    /// The attack step itself, after Bob's five deposits: the outsider call reverts with
    /// "vault", all five FeeData rows survive, and Bob withdraws his full 50,000 BPT.
    function test_patched_outsiderCannotWipeAndBobWithdraws() public {
        (BPT token, Hook hook, Bob bob, address pool) = _deployWithDeposits();
        assertEq(hook.feeLength(address(bob)), 5, "five deposits");

        uint256[] memory zeros = new uint256[](2);
        vm.expectRevert(bytes("vault"));
        hook.onAfterRemoveLiquidity(
            address(this), pool, RemoveLiquidityKind.PROPORTIONAL, 5 * PER, zeros, zeros, zeros,
            abi.encodePacked(address(bob))
        );

        assertEq(hook.feeLength(address(bob)), 5, "rows remain");
        assertTrue(bob.take(hook, 5 * PER), "bob withdraws");
        assertEq(token.balanceOf(address(bob)), 5 * PER, "bob recovered 50,000 BPT");
        assertEq(token.balanceOf(address(hook)), 0, "hook empty");
    }

    /// The vault's own after-remove callback still works: it trims Bob's rows by the
    /// removed amount, and Bob can still withdraw what the remaining rows record.
    function test_patched_vaultCallbackStillTrimsRows() public {
        (BPT token, Hook hook, Bob bob, address pool) = _deployWithDeposits();

        uint256[] memory zeros = new uint256[](2);
        uint256[] memory amountsOutRaw = new uint256[](2);
        amountsOutRaw[0] = 7;
        amountsOutRaw[1] = 9;
        vm.prank(VAULT);
        (bool ok, uint256[] memory adjusted) = hook.onAfterRemoveLiquidity(
            address(this), pool, RemoveLiquidityKind.PROPORTIONAL, 15_000 ether, zeros, amountsOutRaw, zeros,
            abi.encodePacked(address(bob))
        );

        assertTrue(ok, "vault call succeeds");
        assertEq(adjusted[0], 7, "amounts passed through");
        assertEq(adjusted[1], 9, "amounts passed through");
        // 15,000 removed from the last rows: one 10,000 row popped, the next trimmed to 5,000.
        assertEq(hook.feeLength(address(bob)), 4, "one row popped, one trimmed");

        assertTrue(bob.take(hook, 35_000 ether), "bob withdraws the remaining 35,000");
        assertEq(token.balanceOf(address(bob)), 35_000 ether, "bob paid");
        assertEq(hook.feeLength(address(bob)), 0, "rows used up");
    }

    /// Same deployment as the PoC's Exploit (onlyFromVault = false), then Bob deposits 5 x 10,000.
    function _deployWithDeposits() internal returns (BPT token, Hook hook, Bob bob, address pool) {
        token = new BPT();
        pool = address(new BPT());
        hook = new Hook(token, pool, false);
        bob = new Bob();
        token.mint(address(bob), 5 * PER);
        for (uint256 i = 0; i < 5; i++) {
            bob.deposit(hook, token, PER);
        }
    }
}
