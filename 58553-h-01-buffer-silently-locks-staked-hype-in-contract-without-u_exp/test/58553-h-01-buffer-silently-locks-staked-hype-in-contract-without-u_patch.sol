// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager records how much of
// each queued withdrawal the buffer paid, and cancelWithdrawal puts that part back into
// hypeBuffer instead of handing it to redelegateWithdrawnHYPE. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    KHYPE,
    L1Write,
    StakingManager,
    UserActor
} from "../patch/src/test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u.sol";

// Patch verification for finding 58553 (Kinetiq: a cancelled buffer withdrawal is redelegated
// with sendCDeposit and the HYPE is left untracked in StakingManager).
// The control (the bug on the original code) is the PoC's own test,
// test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58553PatchTest is Test {
    uint256 constant BUFFER = 20 ether;
    uint256 constant WITHDRAW = 15 ether;

    /// Same run, patched manager: cancel restores the buffer, nothing is left for
    /// redelegateWithdrawnHYPE, so the run reverts there and the 15 HYPE stays tracked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("No cancelled withdrawals"));
        e.run{value: BUFFER}();
        assertEq(e.stuck(), 0, "run rolled back: nothing recorded as stuck");
        assertEq(address(e).balance, 0, "seed returned to the caller");

        // The same steps one by one, stopping where the run reverted.
        (StakingManager m, KHYPE k, L1Write l1, UserActor user) = _deploy();
        m.fundBuffer{value: BUFFER}();
        k.mint(address(user), WITHDRAW);
        uint256 id = user.approveAndQueue(k, m, WITHDRAW);
        assertEq(m.hypeBuffer(), BUFFER - WITHDRAW, "queue takes 15 from the buffer");

        m.cancelWithdrawal(address(user), id);
        assertEq(m.hypeBuffer(), BUFFER, "cancel puts the 15 HYPE back into the buffer");
        assertEq(m._cancelledWithdrawalAmount(), 0, "nothing queued for redelegation");
        assertEq(m.totalQueuedWithdrawals(), 0, "queue empty");
        assertEq(address(m).balance, BUFFER, "HYPE still in the manager");
        assertEq(m.untracked(), 0, "no HYPE untracked");
        assertEq(k.balanceOf(address(user)), WITHDRAW, "kHYPE returned");

        vm.expectRevert(bytes("No cancelled withdrawals"));
        m.redelegateWithdrawnHYPE();
        assertEq(l1.lastCDeposit(), 0, "no cDeposit for HYPE that never reached L1");
    }

    /// A withdrawal larger than the buffer: only the buffered part returns to the buffer,
    /// the part taken from the validator is still redelegated with cDeposit.
    function test_patched_partialBufferCancelSplitsCorrectly() public {
        (StakingManager m, KHYPE k, L1Write l1, UserActor user) = _deploy();
        m.fundBuffer{value: 10 ether}();
        k.mint(address(user), WITHDRAW);
        uint256 id = user.approveAndQueue(k, m, WITHDRAW);
        assertEq(m.hypeBuffer(), 0, "buffer drained by the 15 HYPE request");

        m.cancelWithdrawal(address(user), id);
        assertEq(m.hypeBuffer(), 10 ether, "10 buffered HYPE back in the buffer");
        assertEq(m._cancelledWithdrawalAmount(), 5 ether, "5 HYPE from the validator left to redelegate");

        m.redelegateWithdrawnHYPE();
        assertEq(l1.lastCDeposit(), 5e8, "cDeposit of the validator part only (8 decimals)");
        assertEq(m._cancelledWithdrawalAmount(), 0, "redelegation counter cleared");
        assertEq(m.untracked(), 0, "no HYPE untracked");
    }

    /// Queueing still draws on the buffer, and two requests are restored independently.
    function test_patched_queueAndCancelStillWork() public {
        (StakingManager m, KHYPE k,, UserActor user) = _deploy();
        m.fundBuffer{value: BUFFER}();
        k.mint(address(user), 12 ether);
        uint256 id1 = user.approveAndQueue(k, m, 4 ether);
        uint256 id2 = user.approveAndQueue(k, m, 8 ether);
        assertEq(m.hypeBuffer(), 8 ether, "both requests paid from the buffer");
        assertEq(m.totalQueuedWithdrawals(), 12 ether, "12 HYPE queued");

        m.cancelWithdrawal(address(user), id1);
        assertEq(m.hypeBuffer(), 12 ether, "first cancel restores 4");
        assertEq(m.totalQueuedWithdrawals(), 8 ether, "second request still queued");
        assertEq(m.untracked(), 0, "accounting balanced after one cancel");

        m.cancelWithdrawal(address(user), id2);
        assertEq(m.hypeBuffer(), BUFFER, "second cancel restores 8");
        assertEq(m.untracked(), 0, "accounting balanced after both");
        assertEq(k.balanceOf(address(user)), 12 ether, "all kHYPE returned");

        vm.expectRevert(bytes("No such withdrawal request"));
        m.cancelWithdrawal(address(user), id1);
    }

    function _deploy() internal returns (StakingManager m, KHYPE k, L1Write l1, UserActor user) {
        k = new KHYPE();
        l1 = new L1Write();
        m = new StakingManager(k, l1, address(this));
        user = new UserActor();
    }
}
