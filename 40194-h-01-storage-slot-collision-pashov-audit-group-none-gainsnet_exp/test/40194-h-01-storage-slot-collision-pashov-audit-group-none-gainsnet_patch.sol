// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Diamond's
// PriceAggregatorStorage.__gap shrinks from 49 to 47 words, so the struct that
// starts at slot 551 ends at slot 600 and no longer overlaps OtcStorage at 601.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.sol";

// Patch verification for finding 40194 (Gains Network H-01, storage slot collision).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40194PatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same attack, patched Diamond: gap[48] is now out of the struct's bounds, so the
    /// tail write reverts with an index panic and the depositor keeps the OTC owner slot.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Diamond diamond = exploit.diamond();
        CollToken token = exploit.token();
        User user = exploit.user();

        vm.expectRevert(stdError.indexOOBError);
        exploit.run();

        // The whole run is rolled back: no deposit was taken, nothing was withdrawn.
        assertEq(token.balanceOf(address(exploit)), 0, "caller got nothing");
        assertEq(token.balanceOf(address(user)), AMOUNT, "depositor keeps 1000");
        assertEq(diamond.owner(), address(0), "OTC owner untouched");
        assertEq(exploit.taken(), 0, "nothing taken");

        // With a deposit in place, the same write still cannot reach the owner slot.
        vm.prank(address(user));
        token.approve(address(diamond), AMOUNT);
        vm.prank(address(user));
        diamond.deposit(AMOUNT);
        vm.expectRevert(stdError.indexOOBError);
        diamond.writeTail(48, uint256(uint160(address(this))));
        assertEq(diamond.owner(), address(user), "owner is still the depositor");

        vm.expectRevert(bytes("owner"));
        diamond.withdraw();
        assertEq(token.balanceOf(address(diamond)), AMOUNT, "1000 stays in the diamond");
    }

    /// The aggregator still owns 50 slots (551..600): its last gap word is slot 600,
    /// and writing every in-bounds gap word leaves the OTC balance and owner intact.
    function test_patched_aggregatorTailStaysInsideItsSlots() public {
        CollToken token = new CollToken();
        Diamond diamond = new Diamond(token);
        User user = new User();
        token.mint(address(user), AMOUNT);
        user.fund(diamond, token, AMOUNT);

        for (uint256 i = 0; i < 47; i++) {
            diamond.writeTail(i, uint256(uint160(address(this))));
        }
        assertEq(vm.load(address(diamond), bytes32(uint256(554))), bytes32(uint256(uint160(address(this)))), "gap 0 is slot 554");
        assertEq(vm.load(address(diamond), bytes32(uint256(600))), bytes32(uint256(uint160(address(this)))), "gap 46 is slot 600");
        assertEq(diamond.balance(), AMOUNT, "slot 601 still the OTC balance");
        assertEq(diamond.owner(), address(user), "slot 602 still the depositor");

        vm.expectRevert(stdError.indexOOBError);
        diamond.writeTail(47, 1);
    }

    /// Honest OTC flow on the patched Diamond: the depositor withdraws their own 1000.
    function test_patched_depositorCanWithdraw() public {
        CollToken token = new CollToken();
        Diamond diamond = new Diamond(token);
        token.mint(address(this), AMOUNT);
        token.approve(address(diamond), AMOUNT);
        diamond.deposit(AMOUNT);
        assertEq(diamond.owner(), address(this), "depositor is owner");

        assertEq(diamond.withdraw(), AMOUNT, "withdrew 1000");
        assertEq(token.balanceOf(address(this)), AMOUNT, "1000 back to the depositor");
        assertEq(diamond.balance(), 0, "OTC balance cleared");
    }
}
