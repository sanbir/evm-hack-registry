// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, RToken, RTokenFixed} from
    "../patch/src/test/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res.sol";

/// Patched RToken: deposit() stores amount / index (scaled principal) and
/// totalSupply() multiplies by the index once. The control is the PoC's own
/// test_exploit_second_deposit_is_scaled_twice (original code, 157.5).
contract Finding66508PatchTest is Test {
    uint256 internal constant ONE_PASS = 154999999999999999999; // 100 * 1.05 + 50, integer scaling

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        // The same run(): with the fix the supply is no longer 157.5, so the
        // exploit's own check fails and nothing is minted to the over-supply probe.
        vm.expectRevert(bytes("reports 157.5"));
        e.run();
        assertEq(address(e.rtoken()), address(0), "run() rolled back");
        assertEq(address(e.marker()), address(0), "no over-supply minted");

        // The same deposit sequence on the patched token reports one pass of the index.
        RToken t = new RToken();
        t.deposit(100 ether);
        t.setIndex(1.05 ether);
        t.deposit(50 ether);
        uint256 supply = t.totalSupply();
        emit log_named_uint("patched supply", supply);
        assertEq(supply, ONE_PASS, "index applied once");
        assertLt(supply, 157.5 ether, "no double scaling");
    }

    function test_patched_supplyTracksScaledDeposits() public {
        RToken t = new RToken();
        RTokenFixed ref = new RTokenFixed();

        // At index 1 deposits add up exactly.
        t.deposit(100 ether);
        ref.deposit(100 ether);
        assertEq(t.totalSupply(), 100 ether, "index 1: supply = deposits");

        // Interest accrues: the existing deposit grows with the index.
        t.setIndex(1.05 ether);
        ref.setIndex(1.05 ether);
        assertEq(t.totalSupply(), 105 ether, "100 grows to 105");

        // A new deposit adds (about) its face value, not face value times the index.
        t.deposit(50 ether);
        ref.deposit(50 ether);
        assertEq(t.totalSupply(), ref.totalSupply(), "matches the reference");
        assertApproxEqAbs(t.totalSupply(), 155 ether, 1, "105 + 50");

        // Further growth applies to all scaled principal once.
        t.setIndex(1.1 ether);
        ref.setIndex(1.1 ether);
        t.deposit(10 ether);
        ref.deposit(10 ether);
        assertEq(t.totalSupply(), ref.totalSupply(), "matches the reference after more growth");
        assertEq(t.deposits(), 3, "every deposit counted");
    }
}
