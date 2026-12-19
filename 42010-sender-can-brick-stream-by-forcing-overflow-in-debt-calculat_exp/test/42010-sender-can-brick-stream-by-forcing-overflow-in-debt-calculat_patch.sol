// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _ongoingDebtOf
// multiplies in uint256 and withdraw/refund downcast only min(debt, balance),
// the fix Sablier shipped in Flow PR 296. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs. The only
// exploit-side change is the totalDebtOf try-return, annotated uint256 so this
// file still compiles against the new return type.
import "../patch/src/test/42010-sender-can-brick-stream-by-forcing-overflow-in-debt-calculat.sol";

// Patch verification for finding 42010 (uint128 overflow in the ongoing-debt
// multiplication). The control (the attack succeeds on the original code) is
// the PoC's own test, test/42010-sender-can-brick-stream-by-forcing-overflow-in-debt-calculat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Sablier42010PatchTest is Test {
    function setUp() public {
        // Match the Playground's fixed anvil block timestamp so the backdated
        // snapshot (12 seconds) is the same state the attack uses.
        vm.warp(0x65b0a380);
    }

    /// Same attack, patched Flow: totalDebtOf returns the uint256 debt instead
    /// of panicking, so the run's own harm check reverts and the deposit is
    /// rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.token();
        SablierFlowLike flow = exploit.flow();

        assertEq(token.balanceOf(address(exploit)), exploit.DEPOSIT_AMOUNT(), "setup: sender funded");
        assertEq(token.balanceOf(address(flow)), 0, "setup: stream empty");

        vm.expectRevert(bytes("harm not demonstrated: totalDebtOf should revert"));
        exploit.run();

        // The reverted run leaves the deposit with the sender. Nothing is stuck
        // in the stream, and the recipient was not paid by a rolled-back call.
        assertEq(token.balanceOf(address(flow)), 0, "stream holds nothing");
        assertEq(token.balanceOf(address(exploit)), exploit.DEPOSIT_AMOUNT(), "deposit stayed with the sender");
        assertEq(token.balanceOf(exploit.recipient()), 0, "recipient received nothing");
        console2.log("patched run reverted; flow balance", token.balanceOf(address(flow)));
        console2.log("sender balance", token.balanceOf(address(exploit)));
    }

    /// Honest flows still work: a sane rate pays and refunds the surplus, and
    /// the extreme rate that used to brick the stream can still be withdrawn.
    function test_patched_debtWithdrawAndRefundStillWork() public {
        MockToken token = new MockToken();
        SablierFlowLike flow = new SablierFlowLike();
        token.mint(address(this), 1_000_000_000);

        uint256 streamId = flow.createAndDeposit(address(this), address(0xBEEF), 100, token, 1_000_000_000, 12);

        // elapsedTime(12) * ratePerSecond(100) = 1200, same as the control.
        uint256 debt = flow.totalDebtOf(streamId);
        assertEq(debt, 1200);
        console2.log("normal debt", debt);

        uint128 withdrawn = flow.withdraw(streamId, address(0xBEEF), 1000);
        assertEq(withdrawn, 1000);
        assertEq(token.balanceOf(address(0xBEEF)), 1000);

        // balance after withdraw = 999_999_000; covered debt = 1200;
        // refundable = 999_997_800. A surplus refund still pays the sender.
        flow.refund(streamId, 500);
        assertEq(token.balanceOf(address(this)), 500);
        assertEq(token.balanceOf(address(flow)), 999_998_500);
        console2.log("normal refundable paid", token.balanceOf(address(this)));

        // Extreme rate: the product no longer panics, and the recipient can
        // withdraw the whole deposit because covered debt is the balance.
        MockToken token2 = new MockToken();
        SablierFlowLike flow2 = new SablierFlowLike();
        uint128 deposit = 1_000_000_000;
        token2.mint(address(this), deposit);
        uint256 id2 = flow2.createAndDeposit(address(this), address(0xCAFE), type(uint128).max, token2, deposit, 12);

        uint256 extremeDebt = flow2.totalDebtOf(id2);
        uint256 expected = 12 * uint256(type(uint128).max);
        assertEq(extremeDebt, expected);
        console2.log("extreme debt", extremeDebt);

        vm.expectRevert(bytes("insufficient refundable"));
        flow2.refund(id2, 1);

        uint128 got = flow2.withdraw(id2, address(0xCAFE), deposit);
        assertEq(got, deposit);
        assertEq(token2.balanceOf(address(0xCAFE)), deposit);
        assertEq(token2.balanceOf(address(flow2)), 0);
        console2.log("extreme withdraw", got);

        // pause() no longer reverts on the same extreme rate. This reduction
        // does not snapshot debt, so after pause the ongoing read is 0 and the
        // deposit is refundable — the assertion is that pause returns and the
        // tokens can still leave.
        MockToken token3 = new MockToken();
        SablierFlowLike flow3 = new SablierFlowLike();
        token3.mint(address(this), deposit);
        uint256 id3 = flow3.createAndDeposit(address(this), address(0xCAFE), type(uint128).max, token3, deposit, 12);
        flow3.pause(id3);
        (,,,,, bool paused,) = flow3.streams(id3);
        assertTrue(paused);
        flow3.refund(id3, deposit);
        assertEq(token3.balanceOf(address(flow3)), 0);
        assertEq(token3.balanceOf(address(this)), deposit);
        console2.log("paused stream refunded", deposit);
    }
}
