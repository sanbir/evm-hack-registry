// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vesting._vested's fully-vested
// check subtracts __initialUnlockTimeOffset from the end bound, as Tapioca fixed it
// (tap-token "fix(C4#111): vested amount calculation"). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta.sol";

// Patch verification for finding 32316 (Tapioca Vesting._vested pays above totalAmount).
// The control (the 549 claim on the original code) is the PoC's own test,
// test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding32316PatchTest is Test {
    uint256 internal constant NOW = 1999;
    uint256 internal constant TOTAL = 500;

    function setUp() public {
        vm.warp(NOW);
    }

    /// Same run, patched Vesting: the claim at timestamp 1999 pays the 500 cap, so the
    /// exploit's check that it was paid 549 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockTAP tap = e.tap();
        Vesting vesting = e.vesting();

        vm.expectRevert(bytes("claimed"));
        e.run();

        // Rolled back: nothing minted, nothing paid.
        assertEq(tap.balanceOf(address(e)), 0, "claimant paid nothing");
        assertEq(tap.balanceOf(address(vesting)), 0, "mint rolled back");
        assertEq(e.claimed(), 0, "no claim recorded");

        // The same state the exploit builds (549 TAP in the vesting contract) now pays
        // exactly the vested total and leaves the 49 extra in the contract.
        tap.mint(address(vesting), 549);
        uint256 paid = vesting.claim();
        assertEq(paid, TOTAL, "claim at 1999 pays the 500 cap");
        assertEq(tap.balanceOf(address(this)), TOTAL, "claimant receives 500");
        assertEq(tap.balanceOf(address(vesting)), 49, "49 stays in the vesting contract");
        assertEq(vesting.fairAmount(), TOTAL, "matches the corrected formula");
        console2.log("patched claim at 1999");
        console2.log(paid);
    }

    /// The patched schedule still vests linearly from start - offset (the initial unlock),
    /// reaches the full 500 exactly at start - offset + duration, and never pays above it.
    function test_patched_scheduleVestsLinearlyUpToTotal() public {
        assertEq(_claimAt(900), 0, "start - offset: nothing vested yet");
        assertEq(_claimAt(1000), 50, "start: the initial unlock (offset 100 of 1000)");
        assertEq(_claimAt(1400), 250, "halfway");
        assertEq(_claimAt(1899), 499, "one second before the end");
        assertEq(_claimAt(1900), TOTAL, "start - offset + duration: fully vested");
        assertEq(_claimAt(1999), TOTAL, "the report's timestamp: capped");
        assertEq(_claimAt(2000), TOTAL, "start + duration");
        assertEq(_claimAt(5000), TOTAL, "long after");

        // Never above the total and never decreasing, over the whole window.
        uint256 prev;
        for (uint256 t = 900; t <= 2100; t += 7) {
            uint256 v = _claimAt(t);
            assertLe(v, TOTAL, "never above totalAmount");
            assertGe(v, prev, "monotonic");
            prev = v;
        }
    }

    /// Fresh token + vesting funded with exactly the allocation; claim at timestamp t.
    function _claimAt(uint256 t) internal returns (uint256 paid) {
        vm.warp(t);
        MockTAP tap = new MockTAP();
        Vesting vesting = new Vesting(address(tap));
        tap.mint(address(vesting), TOTAL);
        paid = vesting.claim();
        assertEq(tap.balanceOf(address(this)), paid, "paid what was vested");
        assertEq(tap.balanceOf(address(vesting)), TOTAL - paid, "rest stays");
        assertEq(vesting.fairAmount(), paid, "claim agrees with the corrected formula");
    }
}
