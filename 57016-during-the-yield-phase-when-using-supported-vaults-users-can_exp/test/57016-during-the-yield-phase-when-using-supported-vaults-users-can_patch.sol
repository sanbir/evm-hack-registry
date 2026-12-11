// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in the yield phase,
// PVault.withdraw redeems the supported-vault shares pUSDe holds, up to the
// shortfall, before it unwraps any sUSDe (Cyfrin's recommendation: call
// redeemRequiredBaseAssets when loose USDe cannot cover the withdrawal).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/57016-during-the-yield-phase-when-using-supported-vaults-users-can.sol";

// Patch verification for finding 57016 (yield-phase withdraw never redeems supported vaults).
// The control (the 600 comes out of sUSDe on the original code) is the PoC's own test,
// test/57016-during-the-yield-phase-when-using-supported-vaults-users-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57016PatchTest is Test {
    address internal constant USER1 = address(0xA11CE);

    /// Same run, patched PVault: the attacker's 600 is paid from its own supported-vault
    /// shares and user1's 1000 exit succeeds, so the run's check that sUSDe is 600 short
    /// fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        USDe usde = e.usde();
        SUSDe susde = e.susde();
        SupportedVault supported = e.supported();
        PVault p = e.p();

        vm.expectRevert(bytes("sUSDe depositor is 600 short"));
        e.run();

        // Rolled back: the attacker holds no USDe and nothing was taken from sUSDe.
        assertEq(usde.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(susde.balanceOf(address(p)), 0, "no sUSDe position was touched");
        assertEq(p.pulledFromSusde(), 0, "nothing pulled from sUSDe");

        // The same state the run builds, step by step on the patched vault.
        usde.mint(address(p), 1000);
        p.depositBase(USER1, 1000);
        p.startYieldPhase();
        usde.mint(address(supported), 600);
        supported.credit(address(this), 600);
        p.depositSupported(address(this), 600);

        uint256 got = p.withdraw(address(this), 600);
        assertEq(got, 600, "the supported-vault depositor is paid 600");
        assertEq(usde.balanceOf(address(this)), 600, "600 USDe received");
        assertEq(p.pulledFromSusde(), 0, "0 pulled from sUSDe");
        assertEq(susde.balanceOf(address(p)), 1000, "user1's 1000 sUSDe untouched");
        assertEq(supported.balanceOf(address(p)), 0, "supported shares redeemed, none locked");

        bool full = p.tryWithdraw(USER1, 1000);
        assertTrue(full, "user1's full exit succeeds");
        assertEq(usde.balanceOf(USER1), 1000, "user1 receives 1000");
        assertEq(susde.balanceOf(address(p)), 0, "sUSDe fully unwound");
        emit log_named_uint("patched: supported-vault depositor USDe (its own 600)", usde.balanceOf(address(this)));
        emit log_named_uint("patched: user1 USDe", usde.balanceOf(USER1));
    }

    /// Partial and mixed withdrawals pay everyone in full: supported-vault shares are
    /// redeemed first, the remainder comes from sUSDe, and pure sUSDe withdrawals work
    /// as before. 1000 base + 600 supported in, 1600 out, nothing left locked.
    function test_patched_withdrawsPayEveryDepositorInFull() public {
        USDe usde = new USDe();
        SUSDe susde = new SUSDe(usde);
        SupportedVault supported = new SupportedVault(usde);
        PVault p = new PVault(usde, susde, supported);
        address user2 = address(0xB0B);

        usde.mint(address(p), 1000);
        p.depositBase(USER1, 1000);
        p.startYieldPhase();
        usde.mint(address(supported), 600);
        supported.credit(user2, 600);
        p.depositSupported(user2, 600);

        // user2 takes 400: all of it from the supported vault.
        assertEq(p.withdraw(user2, 400), 400, "user2 paid 400");
        assertEq(p.pulledFromSusde(), 0, "0 from sUSDe");
        assertEq(supported.balanceOf(address(p)), 200, "200 vault shares left");
        assertEq(susde.balanceOf(address(p)), 1000, "sUSDe untouched");

        // user1 takes 1000: the 200 vault shares first, then 800 from sUSDe.
        assertEq(p.withdraw(USER1, 1000), 1000, "user1 paid 1000");
        assertEq(supported.balanceOf(address(p)), 0, "vault shares redeemed first");
        assertEq(p.pulledFromSusde(), 800, "only the remainder came from sUSDe");
        assertEq(susde.balanceOf(address(p)), 200, "200 sUSDe left");

        // user2 takes the last 200: no vault shares left, so it is a plain sUSDe unwrap.
        assertEq(p.withdraw(user2, 200), 200, "user2 paid 200");
        assertEq(p.pulledFromSusde(), 200, "all from sUSDe");

        assertEq(usde.balanceOf(USER1), 1000, "user1 received 1000");
        assertEq(usde.balanceOf(user2), 600, "user2 received 600");
        assertEq(susde.balanceOf(address(p)), 0, "sUSDe empty");
        assertEq(p.shares(USER1), 0, "user1 shares burned");
        assertEq(p.shares(user2), 0, "user2 shares burned");
    }
}
