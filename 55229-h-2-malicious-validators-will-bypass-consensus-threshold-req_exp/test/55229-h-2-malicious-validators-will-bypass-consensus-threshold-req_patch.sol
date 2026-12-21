// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import "../patch/src/test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req.sol";

/// Patch verification for finding 55229.
/// The control is the original test in
/// test/55229-h-2-malicious-validators-will-bypass-consensus-threshold-req_exp.sol.
///
/// Run offline:
/// forge test --offline -vv
contract Patch_55229 is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(Exploit.InvalidValidatorOrder.selector);
        e.run();

        assertEq(e.votingPower(), 0, "counted power");
        assertEq(e.uniquePower(), 0, "unique power");
        assertFalse(e.accepted(), "not accepted");
        console2.log("patched run reverted; votingPower", e.votingPower());
        console2.log("accepted", e.accepted());
    }

    /// Distinct, strictly increasing signers are counted once each. Equal voting
    /// power is allowed when the signer ids differ. A repeated or unsorted signer
    /// reverts and leaves the tallies at zero. 667 is the same threshold run() uses.
    function test_patched_strictlyIncreasingSignersReachConsensus() public {
        Exploit ok = new Exploit();
        uint256 counted = ok.countOrdered(1, 400, 2, 400);
        assertEq(counted, 800, "equal powers, distinct signers");
        assertEq(ok.votingPower(), 800);
        assertEq(ok.uniquePower(), 800);
        assertTrue(ok.accepted());
        console2.log("distinct equal powers", counted);

        Exploit exact = new Exploit();
        uint256 atThreshold = exact.countOrdered(1, 400, 2, 267);
        assertEq(atThreshold, 667, "meets 667");
        assertEq(exact.votingPower(), 667);
        assertEq(exact.uniquePower(), 667);
        assertTrue(exact.accepted());
        console2.log("at threshold", atThreshold);

        Exploit low = new Exploit();
        uint256 below = low.countOrdered(1, 400, 2, 266);
        assertEq(below, 666, "one under 667");
        assertEq(low.votingPower(), 666);
        assertEq(low.uniquePower(), 666);
        assertFalse(low.accepted());
        console2.log("below threshold", below);

        Exploit dup = new Exploit();
        vm.expectRevert(Exploit.InvalidValidatorOrder.selector);
        dup.countOrdered(1, 400, 1, 400);
        assertEq(dup.votingPower(), 0);
        assertEq(dup.uniquePower(), 0);
        assertFalse(dup.accepted());

        Exploit unordered = new Exploit();
        vm.expectRevert(Exploit.InvalidValidatorOrder.selector);
        unordered.countOrdered(2, 400, 1, 267);
        assertEq(unordered.votingPower(), 0);
        assertFalse(unordered.accepted());

        Exploit zeroSigner = new Exploit();
        vm.expectRevert(Exploit.InvalidValidatorOrder.selector);
        zeroSigner.countOrdered(0, 400, 1, 400);
        assertEq(zeroSigner.votingPower(), 0);
        assertFalse(zeroSigner.accepted());
    }
}
