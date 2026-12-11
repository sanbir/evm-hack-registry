// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.configure() now
// requires a non-zero tokenId and refuses to run once a tokenId is configured, as the
// Pashov Audit Group recommended for IPSeed.spawn(). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31585-catalyst-tokenid-reconfiguration.sol";

// Patch verification for finding 31585 (Catalyst IPSeed tokenId re-configuration drain).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31585-catalyst-tokenid-reconfiguration_exp.sol.
//
// Run offline: forge test --offline -vv
contract Reconfigure31585PatchTest is Test {
    /// Same attack, patched configure(): the second configure(1) reverts, so the whole
    /// attack (including the 100-unit funding and the withdrawal) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.tokenId(), 0, "setup: no tokenId configured");

        vm.expectRevert(bytes("configure: tokenId already configured"));
        e.attack();

        assertEq(bug.tokenId(), 0, "configuration rolled back");
        assertEq(bug.ethByToken(1), 0, "nothing booked or withdrawn for token 1");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// A tokenId can still be configured once, funded and withdrawn; afterwards it
    /// cannot be re-configured (also not to a different id) and the empty id 0 is rejected.
    function test_patched_configureOnceFundWithdrawStillWorks() public {
        Vulnerable bug = new Vulnerable();

        vm.expectRevert(bytes("configure: empty tokenId"));
        bug.configure(0);

        bug.configure(7);
        assertEq(bug.tokenId(), 7, "configured once");
        bug.fund(100);
        assertEq(bug.ethByToken(7), 100, "funded token 7");

        vm.expectRevert(bytes("configure: tokenId already configured"));
        bug.configure(8);
        assertEq(bug.tokenId(), 7, "configuration is final");

        assertEq(bug.withdraw(), 100, "withdraw returns token 7's balance");
        assertEq(bug.ethByToken(7), 0, "balance cleared");
    }
}
