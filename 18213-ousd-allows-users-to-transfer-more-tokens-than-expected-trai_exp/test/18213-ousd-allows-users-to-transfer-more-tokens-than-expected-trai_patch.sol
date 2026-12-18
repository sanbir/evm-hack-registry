// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OUSD.transfer first requires
// value <= balanceOf(msg.sender) ("Transfer greater than balance"), the check Origin added
// to OUSD.transfer in origin-dollar PR #412. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.sol";

// Patch verification for finding 18213 (OUSD transfer of one token more than balanceOf).
// The control (the over-balance transfer succeeds on the original code) is the PoC's own
// test, test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18213PatchTest is Test {
    address internal constant RECIPIENT = address(0xBEEF);

    /// Same attack, patched OUSD: the three-token transfer against a visible balance of
    /// two reverts, so run() reverts and no credits leave the holder.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("Transfer greater than balance"));
        exploit.run();

        // The same state the exploit builds (1 credit at 0.5 credits/token, 2 tokens
        // visible): transferring 3 reverts and the holder keeps its credit.
        OUSD token = new OUSD();
        token.setState(address(this), 1, 5e17);
        assertEq(token.balanceOf(address(this)), 2, "visible balance is 2");

        vm.expectRevert(bytes("Transfer greater than balance"));
        token.transfer(RECIPIENT, 3);

        assertEq(token.creditBalances(address(this)), 1, "credit not deducted");
        assertEq(token.balanceOf(address(this)), 2, "balance unchanged");
        console2.log("patched: visible balance", token.balanceOf(address(this)));
        console2.log("patched: credits after blocked transfer", token.creditBalances(address(this)));
    }

    /// Honest transfers still work: up to the full visible balance at a fractional
    /// credits-per-token, with the credits deducted at the rebasing rate.
    function test_patched_transferUpToBalanceWorks() public {
        OUSD token = new OUSD();
        // 100e18 credits at 0.5 credits per token: 200e18 tokens visible.
        token.setState(address(this), 100e18, 5e17);
        assertEq(token.balanceOf(address(this)), 200e18, "visible balance");

        assertTrue(token.transfer(RECIPIENT, 50e18), "partial transfer");
        assertEq(token.creditBalances(address(this)), 75e18, "25e18 credits deducted");
        assertEq(token.balanceOf(address(this)), 150e18, "150e18 left");

        // Exactly the remaining visible balance goes through and empties the account.
        assertTrue(token.transfer(RECIPIENT, 150e18), "full transfer");
        assertEq(token.creditBalances(address(this)), 0, "all credits spent");
        assertEq(token.balanceOf(address(this)), 0, "nothing left");

        // One more token is rejected.
        vm.expectRevert(bytes("Transfer greater than balance"));
        token.transfer(RECIPIENT, 1);
    }
}
