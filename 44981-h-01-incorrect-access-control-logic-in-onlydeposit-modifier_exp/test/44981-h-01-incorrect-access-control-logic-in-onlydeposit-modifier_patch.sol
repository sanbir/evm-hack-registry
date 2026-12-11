// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Messaging.onlyDeposit rejects a
// caller only when it is neither deposit contract (`&&` instead of `||`), as Pashov's
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/44981-h-01-incorrect-access-control-logic-in-onlydeposit-modifier.sol";

// Patch verification for finding 44981 (onlyDeposit reverts for both deposit contracts).
// The control (both authorized deposit contracts are rejected on the original code) is the
// PoC's own test, test/44981-h-01-incorrect-access-control-logic-in-onlydeposit-modifier_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44981PatchTest is Test {
    /// Same run, patched Messaging: DepositETH's bridge call is accepted, so the run's check
    /// that it was rejected fails. The same two bridge calls then deliver both messages.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Messaging m = e.messaging();
        Deposit ethDep = e.depositETH();
        Deposit usdDep = e.depositUSD();

        vm.expectRevert(bytes("depositETH was accepted"));
        e.run();

        // The DoS is gone: the same bridge calls the run makes now succeed and deliver.
        (bool okEth,) = address(ethDep).call(abi.encodeWithSelector(Deposit.bridge.selector, bytes("eth-user")));
        assertTrue(okEth, "DepositETH is accepted");
        assertEq(m.sent(), 1, "ETH bridge message delivered");
        assertEq(m.lastData(), bytes("eth-user"), "ETH payload recorded");

        (bool okUsd,) = address(usdDep).call(abi.encodeWithSelector(Deposit.bridge.selector, bytes("usd-user")));
        assertTrue(okUsd, "DepositUSD is accepted");
        assertEq(m.sent(), 2, "both bridge messages delivered");
        assertEq(m.lastData(), bytes("usd-user"), "USD payload recorded");
        assertEq(ethDep.escrow(), 0, "eth escrow settled");
        assertEq(usdDep.escrow(), 0, "usd escrow settled");
        console2.log("patched sent");
        console2.log(m.sent());
    }

    /// The access control still holds: only the two recorded deposit contracts may send;
    /// any other caller (here the test contract) reverts with NotDepositContract.
    function test_patched_onlyDepositContractsCanSend() public {
        Messaging m = new Messaging(false);
        Deposit ethDep = new Deposit(m);
        Deposit usdDep = new Deposit(m);
        m.setDeposits(address(ethDep), address(usdDep));

        vm.deal(address(this), 2 ether);
        ethDep.bridge{value: 1 ether}(bytes("eth-user"));
        usdDep.bridge{value: 0.5 ether}(bytes("usd-user"));
        assertEq(m.sent(), 2, "both deposit contracts delivered");
        assertEq(m.attempts(), 2, "two accepted attempts");

        vm.expectRevert(abi.encodeWithSelector(NotDepositContract.selector, address(this)));
        m.sendMessage(bytes("nope"), 101, 0);

        address stranger = address(0xBEEF);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(NotDepositContract.selector, stranger));
        m.sendMessage(bytes("nope"), 101, 0);

        assertEq(m.sent(), 2, "strangers delivered nothing");
        assertEq(m.lastData(), bytes("usd-user"), "last payload is still the USD deposit");
    }
}
