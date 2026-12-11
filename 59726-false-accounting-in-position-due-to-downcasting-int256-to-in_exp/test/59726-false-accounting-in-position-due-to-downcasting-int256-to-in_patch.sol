// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Ledger.clientPositions is an
// int256 mapping and processPositionUpdates stores the int256 sum without the int64
// downcast, the "int256 across the project" fix Ithaca shipped (commit ae69c23). The
// Exploit is the same run; only its two local reads of the getter are typed int256,
// because the getter now returns int256.
import "../patch/src/test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in.sol";

// Patch verification for finding 59726 (int256 position sum downcast to int64).
// The control (the position wraps to int64.min on the original code) is the PoC's own
// test, test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_59726_Int64Downcast_Patch is Test {
    address internal constant CLIENT = 0x2222222222222222222222222222222222222222;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    int64 internal constant SIZE = 4611686018427387904; // 2^62

    /// Same run, patched Ledger: the second 2^62 update stores +2^63, so the exploit's
    /// check that the position wrapped to int64.min fails and nothing is marked.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();

        vm.expectRevert(bytes("wrapped"));
        exp.run();

        // The run was rolled back: no ledger, no marker, no false balance.
        assertEq(address(exp.ledger()), address(0), "run rolled back");
        assertEq(address(exp.marker()), address(0), "no marker minted");

        // The same two updates on the patched Ledger store the true sum.
        Ledger ledger = new Ledger();
        Ledger.PositionParam[] memory one = new Ledger.PositionParam[](1);
        one[0] = Ledger.PositionParam({contractId: 1, client: CLIENT, size: SIZE});
        ledger.updatePositions(one);
        ledger.updatePositions(one);

        int256 pos = ledger.clientPositions(1, CLIENT);
        emit log_named_int("patched client position", pos);
        assertEq(pos, int256(9223372036854775808), "2^62 + 2^62 = +2^63");
        assertNotEq(pos, int256(type(int64).min), "no wrap to int64.min");
        assertGt(pos, 0, "long stays long");
    }

    /// The patched Ledger still books ordinary longs and shorts, per contract and client,
    /// across a batch, and a position can go short past int64.min without wrapping.
    function test_patched_positionsNetCorrectly() public {
        Ledger ledger = new Ledger();
        address other = address(0xBEEF);

        Ledger.PositionParam[] memory batch = new Ledger.PositionParam[](3);
        batch[0] = Ledger.PositionParam({contractId: 1, client: CLIENT, size: 5e18});
        batch[1] = Ledger.PositionParam({contractId: 1, client: CLIENT, size: -2e18});
        batch[2] = Ledger.PositionParam({contractId: 2, client: other, size: -7e18});
        ledger.updatePositions(batch);

        assertEq(ledger.clientPositions(1, CLIENT), 3e18, "long nets to 3e18");
        assertEq(ledger.clientPositions(2, other), -7e18, "short of 7e18");
        assertEq(ledger.clientPositions(2, CLIENT), 0, "untouched contract id");

        // Empty batch is a no-op.
        ledger.updatePositions(new Ledger.PositionParam[](0));
        assertEq(ledger.clientPositions(1, CLIENT), 3e18, "empty batch");

        // Two int64.min shorts sum to -2^64, kept exactly.
        Ledger.PositionParam[] memory shortMin = new Ledger.PositionParam[](2);
        shortMin[0] = Ledger.PositionParam({contractId: 3, client: other, size: type(int64).min});
        shortMin[1] = Ledger.PositionParam({contractId: 3, client: other, size: type(int64).min});
        ledger.updatePositions(shortMin);
        assertEq(ledger.clientPositions(3, other), -(int256(1) << 64), "short of 2^64");
    }
}
