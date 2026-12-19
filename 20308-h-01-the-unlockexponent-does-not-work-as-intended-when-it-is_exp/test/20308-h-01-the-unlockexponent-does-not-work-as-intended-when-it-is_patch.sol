// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _getWithdrawableAmount
// uses a linear factor. unlockExponent is still stored and is not applied.
// Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/20308-h-01-the-unlockexponent-does-not-work-as-intended-when-it-is.sol";

// Patch verification for finding 20308 (Zerem unlockExponent).
// The control (exponent 0 pays total/1e8 and leaves the rest stuck) is the PoC's
// own test, test/20308-h-01-the-unlockexponent-does-not-work-as-intended-when-it-is_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20308PatchTest is Test {
    uint256 constant TOTAL = 1e18;

    function _lock(uint256 exponent) internal returns (Token token, ZeremVault vault) {
        token = new Token();
        vault = new ZeremVault(token, exponent);
        token.mint(address(this), TOTAL);
        token.approve(address(vault), TOTAL);
        vault.lock(TOTAL);
    }

    /// Same run, patched vault: the same-block claim pays 0, not total/1e8, so
    /// Exploit.run reverts and the lock is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("only total/1e8"));
        e.run();

        assertEq(e.token().balanceOf(address(e.vault())), 0, "vault holds nothing");
        assertEq(e.token().balanceOf(address(e)), 0, "holder was not paid");
        assertEq(e.vault().claimed(), 0, "no claim recorded");
        assertEq(e.vault().totalAmount(), 0, "lock rolled back");
        assertEq(e.vault().unlockExponent(), 0, "exponent still stored");
        console2.log("patched vault balance");
        console2.log(e.token().balanceOf(address(e.vault())));
    }

    /// Honest locks vest linearly for every stored exponent. Exponent 0 pays the
    /// full balance at the end of the period, exponent 1 pays half at halfway,
    /// and exponent 2 at 100s of 100000 pays total/1000 rather than everything.
    function test_patched_linearSchedulePaysElapsedFraction() public {
        (Token t0, ZeremVault v0) = _lock(0);
        assertEq(v0.unlockExponent(), 0, "exponent 0 still stored");
        uint256 immediate = v0.claim();
        assertEq(immediate, 0, "same block pays 0, not total/1e8");
        assertEq(t0.balanceOf(address(v0)), TOTAL, "full lock still in the vault");
        vm.warp(block.timestamp + v0.unlockPeriodSec());
        uint256 paid0 = v0.claim();
        assertEq(paid0, TOTAL, "exponent 0 pays the full lock at the end of the period");
        assertEq(t0.balanceOf(address(v0)), 0, "exponent 0 vault empty");
        assertEq(t0.balanceOf(address(this)), TOTAL, "exponent 0 holder received all");

        (Token t1, ZeremVault v1) = _lock(1);
        vm.warp(block.timestamp + v1.unlockPeriodSec() / 2);
        uint256 half = v1.claim();
        assertEq(half, TOTAL / 2, "halfway pays half");
        assertEq(t1.balanceOf(address(v1)), TOTAL / 2, "half still locked");
        vm.warp(block.timestamp + v1.unlockPeriodSec() / 2);
        uint256 rest = v1.claim();
        assertEq(rest, TOTAL / 2, "second claim pays the remainder");
        assertEq(t1.balanceOf(address(v1)), 0, "linear vault empty");
        assertEq(t1.balanceOf(address(this)), TOTAL, "linear holder received all");

        (Token t2, ZeremVault v2) = _lock(2);
        vm.warp(block.timestamp + 100);
        uint256 early = v2.claim();
        assertEq(early, TOTAL / 1000, "100s of a 100000s period pays 0.1%");
        assertEq(t2.balanceOf(address(v2)), TOTAL - early, "the rest stays until the period elapses");
        vm.warp(block.timestamp + v2.unlockPeriodSec());
        uint256 later = v2.claim();
        assertEq(later, TOTAL - early, "after the period the cap pays the remainder");
        assertEq(t2.balanceOf(address(v2)), 0, "exponent 2 vault empty");

        console2.log("exponent 0 full period");
        console2.log(paid0);
        console2.log("exponent 1 halfway");
        console2.log(half);
        console2.log("exponent 2 at 100s");
        console2.log(early);
    }
}
