// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AutomationMaster.generateOrderId
// consumes a per-sender nonce and hashes (sender, nonce, blockhash(block.number - 1)), the
// fix Oku shipped in gfx-labs/oku-custom-order-types commit 9128d1e. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val.sol";

// Patch verification for finding 44377 (StopLimit / Bracket order id collision).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_exp.sol.
//
// Run offline: forge test --offline -vv
contract OrderIdCollisionPatchTest is Test {
    /// Same attack, patched AutomationMaster: the stop-limit gets a different id from the
    /// attacker's bracket order, so the run's own check that the ids collided reverts and
    /// nothing is overwritten or refunded twice.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDT usdt = e.usdt();
        Bracket bracket = e.bracket();
        uint96 victimId = e.victimOrderId();
        assertEq(usdt.balanceOf(address(bracket)), 5000e6, "setup: victim escrow in Bracket");

        vm.expectRevert(bytes("ids diverged"));
        e.run();

        // The whole run is rolled back: the attacker keeps its 15,000 and gains nothing,
        // the victim's 5,000 escrow is still in Bracket and still booked.
        assertEq(e.profit(), 0, "no profit");
        assertEq(usdt.balanceOf(address(e)), 15000e6, "attacker holds only its own deposit");
        assertEq(usdt.balanceOf(address(bracket)), 5000e6, "victim escrow intact");
        assertEq(bracket.amountInOf(victimId), 5000e6, "victim order still booked");
        assertEq(bracket.pendingCount(), 1, "only the victim order is pending");

        // The victim can still withdraw its full escrow.
        vm.prank(address(e.victim()));
        bracket.cancelOrder(victimId);
        assertEq(usdt.balanceOf(address(e.victim())), 5000e6, "victim made whole");
        assertEq(usdt.balanceOf(address(bracket)), 0, "Bracket balanced");
    }

    /// Honest flow on the patched code: one user opens a bracket order and a stop-limit in
    /// the same block. The ids differ, the stop fill opens its own bracket order, each cancel
    /// refunds exactly that order's deposit, a repeated cancel reverts and the victim's
    /// escrow is untouched.
    function test_patched_bracketAndStopFillGetDistinctIds() public {
        MockUSDT usdt = new MockUSDT();
        AutomationMaster master = new AutomationMaster();
        Bracket bracket = new Bracket(address(master), address(usdt));
        StopLimit stop = new StopLimit(address(master), address(bracket), address(usdt));
        bracket.registerStopLimit(address(stop));
        Victim victim = new Victim();

        usdt.mint(address(victim), 5000e6);
        uint96 victimId = victim.openBracket(bracket, usdt, 5000e6);

        usdt.mint(address(this), 15000e6);
        usdt.approve(address(bracket), 5000e6);
        uint96 bracketId = bracket.createOrder(5000e6, address(this));
        usdt.approve(address(stop), 10000e6);
        uint96 stopId = stop.createOrder(10000e6, address(this));

        assertTrue(bracketId != stopId, "same-block ids still collide");
        assertTrue(bracketId != victimId && stopId != victimId, "collides with victim id");

        stop.performUpkeep();
        assertEq(bracket.pendingCount(), 3, "fill did not open a distinct order");
        assertEq(bracket.amountInOf(bracketId), 5000e6, "bracket order was overwritten");
        assertEq(bracket.amountInOf(stopId), 10000e6, "stop fill not booked");
        assertEq(bracket.copiesOf(bracketId), 1, "bracket id pending twice");
        assertEq(bracket.copiesOf(stopId), 1, "stop id pending twice");
        assertEq(usdt.balanceOf(address(bracket)), 20000e6, "Bracket holds all three deposits");

        bracket.cancelOrder(bracketId);
        assertEq(usdt.balanceOf(address(this)), 5000e6, "first cancel refunds 5,000");
        bracket.cancelOrder(stopId);
        assertEq(usdt.balanceOf(address(this)), 15000e6, "second cancel refunds 10,000");

        vm.expectRevert(bytes("Order not active"));
        bracket.cancelOrder(bracketId);

        vm.prank(address(victim));
        bracket.cancelOrder(victimId);
        assertEq(usdt.balanceOf(address(victim)), 5000e6, "victim made whole");
        assertEq(usdt.balanceOf(address(bracket)), 0, "Bracket balanced");
    }

    /// The same sender asking for ids repeatedly in one block gets a fresh id every time.
    function test_patched_sameBlockIdsAreUnique() public {
        AutomationMaster master = new AutomationMaster();
        uint96 a = master.generateOrderId(address(0xBEEF));
        uint96 b = master.generateOrderId(address(0xBEEF));
        uint96 c = master.generateOrderId(address(0xBEEF));
        assertTrue(a != b && b != c && a != c, "ids repeat within a block");
    }
}
