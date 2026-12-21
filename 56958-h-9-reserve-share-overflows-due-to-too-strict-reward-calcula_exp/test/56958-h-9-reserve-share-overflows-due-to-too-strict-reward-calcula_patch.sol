// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DustReserve.deposit
// refuses to mint proportional shares when amount or vault balance is below
// MIN_TRIM = 100, the floor Burve shipped in PR 78. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula.sol";

// Patch verification for finding 56958 (reserve share overflow from dust deposits).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula_exp.sol.
//
// Run offline: forge test --offline -vv
contract ReserveShareOverflowPatchTest is Test {
    /// Same run, patched reserve: the inflate deposit sees vault balance 1 and
    /// reverts with MIN_TRIM, so shares never inflate and the overflow DoS never starts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DustReserve reserve = e.reserve();
        Vault vault = e.vault();
        MockERC20 token = e.token();

        vm.expectRevert(bytes("MIN_TRIM"));
        e.run();

        // The run was rolled back: no inflated shares, no overflow flag, vault empty.
        assertFalse(e.overflowDoS(), "DoS flag unset");
        assertEq(reserve.shares(), 0, "shares not inflated");
        assertEq(e.finalShares(), 0, "finalShares unset");
        assertEq(vault.balance(), 0, "vault observed balance unset");
        assertEq(token.balanceOf(address(vault)), 0, "vault holds no tokens");
        assertEq(token.balanceOf(address(reserve)), 0, "reserve holds no tokens");
    }

    /// Honest deposits still mint: the empty-reserve seed uses SHARE_RESOLUTION,
    /// a later deposit above MIN_TRIM mints proportionally, and a dust deposit
    /// is refused without changing shares.
    function test_patched_depositMintsProportionalShares() public {
        MockERC20 token = new MockERC20();
        Vault vault = new Vault(token);
        DustReserve reserve = new DustReserve(vault, token);

        token.mint(address(this), 10_000);
        token.approve(address(reserve), type(uint256).max);

        uint256 minted1 = reserve.deposit(1000);
        assertEq(minted1, 1000 * 100, "first mint uses SHARE_RESOLUTION");
        assertEq(reserve.shares(), 100_000, "shares after seed");
        assertEq(vault.balance(), 1000, "observed balance after seed");

        uint256 minted2 = reserve.deposit(500);
        assertEq(minted2, (500 * 100_000) / 1000, "proportional mint");
        assertEq(reserve.shares(), 150_000, "shares after second deposit");

        vm.expectRevert(bytes("MIN_TRIM"));
        reserve.deposit(1);
        assertEq(reserve.shares(), 150_000, "dust deposit minted nothing");
        assertEq(reserve.MIN_TRIM(), 100, "MIN_TRIM is the protocol floor");
    }
}
