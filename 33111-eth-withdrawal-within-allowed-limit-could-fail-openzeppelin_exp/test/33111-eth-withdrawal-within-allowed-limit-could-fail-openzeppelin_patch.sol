// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Mailbox.withdraw snapshots
// address(this).balance when a new window opens and computes the daily cap from that
// snapshot, as OpenZeppelin recommended. Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import {Mailbox, StuckMarker, Exploit} from
    "../patch/src/test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin.sol";

// Patch verification for finding 33111 (zkSync Mailbox ETH withdrawal limit).
// The control (the second withdrawal inside the opening cap reverts on the original code)
// is the PoC's own test, test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding33111PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Mailbox: the 40 ETH withdrawal is paid, so the run's own check
    /// that it was blocked fails and nothing is marked as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Mailbox mailbox = e.mailbox();
        StuckMarker stuck = e.stuck();

        vm.expectRevert(bytes("second withdrawal paid"));
        e.run{value: 1000 ether}();

        assertEq(stuck.balanceOf(SINK), 0, "no ETH marked as locked");
        assertEq(address(mailbox).balance, 0, "run rolled back: nothing seeded");
        assertEq(address(e).balance, 0, "exploit kept nothing");

        // The same two withdrawals, made directly against a patched Mailbox, both pay.
        Mailbox m = new Mailbox();
        m.seed{value: 1000 ether}();
        uint256 before = address(this).balance;
        m.withdraw(60 ether);
        assertEq(m.lastCap(), 100 ether, "first cap: 10% of 1000");
        m.withdraw(40 ether);
        assertEq(m.lastCap(), 100 ether, "second cap still 10% of the opening 1000, not 94");
        assertEq(m.lastUsed(), 100 ether, "window used 100");
        assertEq(address(this).balance - before, 100 ether, "both withdrawals paid");
        assertEq(address(m).balance, 900 ether, "900 ETH remains, nothing stuck");
        emit log_named_decimal_uint("second cap (ETH)", m.lastCap(), 18);
        emit log_named_decimal_uint("mailbox balance (ETH)", address(m).balance, 18);
    }

    /// The daily limit still works: anything beyond 10% of the opening balance reverts with
    /// w4, and a new window snapshots the then-current balance.
    function test_patched_dailyCapStillEnforced() public {
        Mailbox m = new Mailbox();
        m.seed{value: 1000 ether}();

        vm.expectRevert(bytes("w4"));
        m.withdraw(100 ether + 1);

        m.withdraw(100 ether);
        assertEq(m.snapshotBalance(), 1000 ether, "cap base is the opening balance");
        vm.expectRevert(bytes("w4"));
        m.withdraw(1);
        assertEq(address(m).balance, 900 ether, "only the 100 ETH cap left");

        // Next day: the window resets and the cap is 10% of the 900 ETH held at its start.
        vm.warp(block.timestamp + 1 days);
        m.withdraw(50 ether);
        assertEq(m.snapshotBalance(), 900 ether, "new window snapshots 900");
        assertEq(m.lastCap(), 90 ether, "new cap 90");
        m.withdraw(40 ether);
        assertEq(m.withdrawnAmountInWindow(), 90 ether, "window used 90");
        vm.expectRevert(bytes("w4"));
        m.withdraw(1);
        assertEq(address(m).balance, 810 ether, "810 ETH remains");
    }

    receive() external payable {}
}
