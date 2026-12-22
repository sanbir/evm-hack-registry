// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): initiateWithdraw no longer
// packs `++s_batchNonce` into the request id. Each request gets its own
// DineroCooldownHolder, whose address is the id, the design Notional shipped in
// notional-v4 PR #20. Everything else, including the Exploit, is the vulnerable file.
import "../patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi.sol";

// Patch verification for finding 62487 (uint16 s_batchNonce overflow bricks Dinero withdrawals).
// The control (the withdrawal reverts on the original code) is the PoC's own test,
// test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi_exp.sol.
//
// Run: forge test --offline -vv
contract DineroNonceOverflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant DEPOSIT = 50 ether;
    uint16 internal constant NONCE_MAX = 65535;

    /// Same attack, patched manager: with the old counter at its uint16 max, the
    /// depositor's withdrawal still goes through, so nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        exp.run();

        DineroWithdrawRequestManager manager = exp.manager();
        PxETH px = exp.pxETH();
        PirexETHMock pirex = exp.pirex();
        StuckMarker stuck = exp.stuck();

        // The exploit's precondition holds: the old counter sits at its uint16 max.
        assertEq(manager.batchNonce(), NONCE_MAX, "counter seeded to its uint16 max");
        // The withdrawal did not revert: no deposit is marked as locked.
        assertEq(stuck.balanceOf(SINK), 0, "nothing locked");
        // The 50 pxETH left the manager and was handed to PirexETH for redemption.
        assertEq(px.balanceOf(address(manager)), 0, "manager no longer holds the deposit");
        assertEq(px.balanceOf(address(pirex)), DEPOSIT, "deposit is being redeemed");
        emit log_named_decimal_uint("pxETH locked (patched)", stuck.balanceOf(SINK), 18);
        emit log_named_decimal_uint("pxETH in redemption at PirexETH", px.balanceOf(address(pirex)), 18);

        // Later withdrawals keep working too, still with the counter at its max.
        px.mint(address(manager), DEPOSIT);
        uint256 requestId = manager.initiateWithdraw(DEPOSIT);
        assertGt(requestId, 0, "request id issued");
        assertEq(px.balanceOf(address(pirex)), 2 * DEPOSIT, "second deposit redeemed");
        assertEq(manager.batchNonce(), NONCE_MAX, "counter is never incremented");
        emit log_named_uint("request id after the old cap", requestId);
    }

    /// Normal withdrawals: each request gets its own holder, ids are unique, and each
    /// holder records the PirexETH batch range of its redemption.
    function test_patched_withdrawRequestsAreUniqueAndRecordBatches() public {
        PxETH px = new PxETH();
        UpxETH up = new UpxETH();
        PirexETHMock pirex = new PirexETHMock(px, up);
        DineroWithdrawRequestManager manager = new DineroWithdrawRequestManager(pirex, px);
        px.mint(address(manager), 3 * DEPOSIT);

        uint256 id1 = manager.initiateWithdraw(DEPOSIT);
        uint256 id2 = manager.initiateWithdraw(2 * DEPOSIT);
        assertTrue(id1 != id2, "request ids are unique");

        DineroCooldownHolder h1 = DineroCooldownHolder(address(uint160(id1)));
        DineroCooldownHolder h2 = DineroCooldownHolder(address(uint160(id2)));
        assertEq(h1.manager(), address(manager), "holder 1 belongs to the manager");
        assertEq(h1.initialBatchId(), pirex.batchId(), "holder 1 initial batch");
        assertEq(h1.finalBatchId(), pirex.batchId(), "holder 1 final batch");
        assertEq(h2.initialBatchId(), pirex.batchId(), "holder 2 initial batch");

        assertEq(px.balanceOf(address(manager)), 0, "manager redeemed everything");
        assertEq(px.balanceOf(address(pirex)), 3 * DEPOSIT, "PirexETH received all 150 pxETH");
        assertEq(px.balanceOf(address(h1)), 0, "holder 1 passed its pxETH on");

        // A holder only starts once, and only for its manager.
        vm.expectRevert();
        h1.startCooldown(1);
        vm.prank(address(manager));
        vm.expectRevert();
        h1.startCooldown(1);
    }
}
