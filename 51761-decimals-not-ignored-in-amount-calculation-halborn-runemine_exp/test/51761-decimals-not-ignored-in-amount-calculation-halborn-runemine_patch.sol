// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Adapter.bridge scales the
// 8-decimal source amount down to 6-decimal destination units before the fee, as
// Halborn finding 7.3 recommends. Everything else is byte-for-byte the vulnerable
// file, including FixedAdapter and the Exploit run.
import "../patch/src/test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine.sol";

// Patch verification for finding 51761 (Adapter.bridge ignores token decimals).
// The control (the raw-integer payout happens on the original code) is the PoC's own
// test, test/51761-decimals-not-ignored-in-amount-calculation-halborn-runemine_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51761PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Adapter: fee is 10000 rather than 1000000, so the exploit's
    /// check of the old fee reverts and the destination mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dest dest = e.dest();
        Harm harm = e.harm();
        address user = address(e.user());

        vm.expectRevert(bytes("fee"));
        e.run();

        assertEq(dest.balanceOf(user), 0, "user unpaid");
        assertEq(harm.balanceOf(SINK), 0, "no excess marked");
        assertEq(e.buggyOut(), 0, "run rolled back");

        // After the revert the patched adapter still prices one source token correctly.
        (uint256 fee, uint256 out) = e.buggy().bridge(user, e.AMOUNT());
        assertEq(fee, 10_000, "scaled fee");
        assertEq(out, 990_000, "scaled payout");
        assertEq(dest.balanceOf(user), 990_000, "user credited fair amount");
        console2.log("patched fee");
        console2.log(fee);
        console2.log("patched payout");
        console2.log(out);
    }

    /// An honest bridge still pays 0.99 destination tokens per source token, and a
    /// two-token amount scales the same way.
    function test_patched_bridgePaysScaledDestinationUnits() public {
        Dest dest = new Dest();
        Adapter adapter = new Adapter(address(dest));
        Recipient user = new Recipient();

        (uint256 fee, uint256 out) = adapter.bridge(address(user), 100_000_000);
        assertEq(fee, 10_000, "1 token fee");
        assertEq(out, 990_000, "1 token payout");
        assertEq(dest.balanceOf(address(user)), 990_000, "1 token credited");

        Recipient user2 = new Recipient();
        (uint256 fee2, uint256 out2) = adapter.bridge(address(user2), 200_000_000);
        assertEq(fee2, 20_000, "2 token fee");
        assertEq(out2, 1_980_000, "2 token payout");
        assertEq(dest.balanceOf(address(user2)), 1_980_000, "2 tokens credited");
        assertEq(adapter.FEE_PERCENT(), 10, "fee percent unchanged");
        assertEq(adapter.SRC_DECIMALS(), 8, "src decimals unchanged");
        assertEq(adapter.DST_DECIMALS(), 6, "dst decimals unchanged");
    }
}
