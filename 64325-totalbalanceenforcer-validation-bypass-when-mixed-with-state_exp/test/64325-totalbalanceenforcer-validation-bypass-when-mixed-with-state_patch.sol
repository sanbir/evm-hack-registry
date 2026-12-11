// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BalanceTracker counts the
// TotalBalanceEnforcers still to run (validationRemaining), and afterAllHook validates
// only when the last of them runs - the counter MetaMask added in delegation-framework
// PR 144. Everything else, including the Exploit and AliceAccount, is the vulnerable file.
import "../patch/src/test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state.sol";

// Patch verification for finding 64325 (TotalBalanceEnforcer early-return bypass).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64325-totalbalanceenforcer-validation-bypass-when-mixed-with-state_exp.sol.
//
// Run offline: forge test --offline -vv
contract TotalBalanceBypassPatchTest is Test {
    bytes32 constant KEY = keccak256("shared-recipient-key");

    receive() external payable {}

    /// Same attack, patched enforcer: Dave's afterAllHook is now the last one on the shared
    /// key, so it validates the final balance, sees the 3.3 ETH decrease against the 1.5 ETH
    /// the two caveats allow, and reverts. The whole chain, Bob's payment included, is undone.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AliceAccount alice = e.alice();
        BobRecipient bob = e.bob();
        uint256 mine = address(this).balance;

        vm.expectRevert(bytes("TotalBalance: decrease exceeded"));
        e.run{value: 10 ether}();

        assertFalse(alice.executed(), "chain did not execute");
        assertEq(address(bob).balance, 0, "bob received no payment");
        assertEq(address(e.sink()).balance, 0, "primary transfer rolled back");
        assertEq(address(this).balance, mine, "funder keeps its 10 ETH");
        (uint256 before_, uint256 inc_, uint256 dec_, uint256 rem_) = e.balEnf().balanceTracker(KEY);
        assertEq(before_ + inc_ + dec_ + rem_, 0, "no tracker state left");
    }

    /// Honest 3-enforcer chain whose final decrease (0.3 primary + 1.2 payment = 1.5 ETH) stays
    /// within the summed caps (1 + 0.5 ETH): it completes, Bob is paid, and the tracker is
    /// cleared by the last enforcer.
    function test_patched_chainWithinLimitsSucceeds() public {
        (TotalBalanceEnforcer balEnf, AliceAccount alice, BobRecipient bob, Sink sink) = _deploy();

        alice.executeChain(KEY, address(sink), 0.3 ether, 1.2 ether);

        assertTrue(alice.executed(), "executed");
        assertEq(address(bob).balance, 1.2 ether, "bob paid");
        assertEq(address(sink).balance, 0.3 ether, "primary done");
        assertEq(address(alice).balance, 8.5 ether, "alice lost exactly 1.5 ETH");
        (uint256 before_, uint256 inc_, uint256 dec_, uint256 rem_) = balEnf.balanceTracker(KEY);
        assertEq(before_ + inc_ + dec_ + rem_, 0, "tracker cleared after last validation");
    }

    /// One wei over the summed cap, paid mid-chain by the payment enforcer, is caught by the
    /// last TotalBalanceEnforcer.
    function test_patched_midChainPaymentOverLimitReverts() public {
        (, AliceAccount alice, BobRecipient bob, Sink sink) = _deploy();

        vm.expectRevert(bytes("TotalBalance: decrease exceeded"));
        alice.executeChain(KEY, address(sink), 0.3 ether, 1.2 ether + 1);

        assertEq(address(bob).balance, 0, "bob not paid");
        assertEq(address(alice).balance, 10 ether, "alice untouched");
    }

    /// A single enforcer on its own still validates on its (only) afterAllHook.
    function test_patched_singleEnforcerStillValidates() public {
        TotalBalanceEnforcer balEnf = new TotalBalanceEnforcer();
        address acct = makeAddr("acct");
        vm.deal(acct, 5 ether);

        balEnf.beforeAllHook(KEY, acct, 1 ether);
        vm.deal(acct, 4 ether); // 1 ETH decrease: allowed
        balEnf.afterAllHook(KEY, acct);
        (uint256 before_,,, uint256 rem_) = balEnf.balanceTracker(KEY);
        assertEq(before_ + rem_, 0, "cleared");

        balEnf.beforeAllHook(KEY, acct, 1 ether);
        vm.deal(acct, 2.9 ether); // 1.1 ETH decrease: over the cap
        vm.expectRevert(bytes("TotalBalance: decrease exceeded"));
        balEnf.afterAllHook(KEY, acct);
    }

    function _deploy() internal returns (TotalBalanceEnforcer balEnf, AliceAccount alice, BobRecipient bob, Sink sink) {
        balEnf = new TotalBalanceEnforcer();
        PaymentEnforcer payEnf = new PaymentEnforcer();
        sink = new Sink();
        bob = new BobRecipient();
        alice = new AliceAccount(balEnf, payEnf, address(bob));
        (bool ok,) = address(alice).call{value: 10 ether}("");
        require(ok, "fund alice");
    }
}
