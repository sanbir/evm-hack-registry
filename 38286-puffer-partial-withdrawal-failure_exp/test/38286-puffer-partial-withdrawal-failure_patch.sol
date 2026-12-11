// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.withdraw()
// now reverts the whole batch when a request fails, instead of returning early
// and leaving the later requests silently unhandled. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38286-puffer-partial-withdrawal-failure.sol";

// Patch verification for finding 38286 (PufferVault partial withdrawal failure).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38286-puffer-partial-withdrawal-failure_exp.sol.
//
// Run offline: forge test --offline -vv
contract PartialWithdrawal38286PatchTest is Test {
    /// Same attack, patched withdraw(): the failing request reverts the batch, so
    /// no request is half-handled and the exploit records no success.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.processed(), 0, "setup: nothing processed");

        vm.expectRevert(bytes("withdraw: request failed, whole batch reverted"));
        e.attack();

        assertEq(bug.processed(), 0, "no partial batch left behind");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// A batch of valid requests is still processed in full.
    function test_patched_validBatchFullyProcessed() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        uint256[] memory requests = new uint256[](3);
        requests[0] = 1;
        requests[1] = 3;
        requests[2] = 4;
        bug.withdraw(requests);

        assertEq(bug.processed(), 3, "every valid request processed");
    }

    /// After the failing batch reverts, resubmitting it without the failing
    /// request handles every remaining request (no request lost).
    function test_patched_retryWithoutFailedRequest() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        uint256[] memory bad = new uint256[](3);
        bad[0] = 1;
        bad[1] = 2;
        bad[2] = 3;
        vm.expectRevert(bytes("withdraw: request failed, whole batch reverted"));
        bug.withdraw(bad);
        assertEq(bug.processed(), 0, "failed batch changed nothing");

        uint256[] memory retry = new uint256[](2);
        retry[0] = 1;
        retry[1] = 3;
        bug.withdraw(retry);
        assertEq(bug.processed(), 2, "requests 1 and 3 both processed on retry");
    }
}
