// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DineroWithdrawRequestManager gives
// every withdrawal request its own DineroCooldownHolder, the fix Notional shipped in
// notional-v4 PR #20. PirexETH mints each request's upxETH to its holder, and finalize redeems
// only that holder's balance. The mocks, Victim and Exploit are the vulnerable file unchanged.
import "../patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.sol";

// Patch verification for finding 62484 (Dinero batch overlap lets the first finalizer take the
// next request's upxETH). The control (the attack succeeds on the original code) is the PoC's own
// test, test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62484PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched manager: the attacker's finalize returns only its own 40, so the
    /// exploit's `require(gotA == 64 ether, "A took 64")` reverts and the whole run unwinds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 80 ether);

        vm.expectRevert(bytes("A took 64"));
        e.run{value: 80 ether}();

        assertEq(e.weth().balanceOf(SINK), 0, "nothing stolen");
        assertEq(e.weth().balanceOf(address(e.victim())), 0, "victim not underpaid (run rolled back)");
        assertEq(address(e.pirex()).balance, 0, "no ETH left Pirex");
        assertEq(address(this).balance, 80 ether, "the 80 ETH came back");
    }

    /// The attack's exact steps on the patched manager, without the exploit's buggy-value checks:
    /// both overlapping requests are paid exactly 40 WETH, in either finalize order.
    function test_patched_overlappingRequestsEachGetTheirOwn40() public {
        _overlap(true);
        _overlap(false);
    }

    function _overlap(bool attackerFirst) internal {
        (PxETH px, UpxETH upx, WETH9 weth, PirexETH pirex, DineroWithdrawRequestManager manager) = _deploy();
        vm.deal(address(pirex), 80 ether);

        Victim a = new Victim();
        Victim b = new Victim();
        px.mint(address(a), 40 ether);
        px.mint(address(b), 40 ether);
        uint256 reqA = a.open(manager, px, 40 ether);
        uint256 reqB = b.open(manager, px, 40 ether);

        // The batches still overlap exactly as in the attack: A has 32 + 8, B has 24 + 16.
        assertEq(upx.balanceOf(address(uint160(reqA)), 1), 32 ether, "A batch 1");
        assertEq(upx.balanceOf(address(uint160(reqA)), 2), 8 ether, "A batch 2");
        assertEq(upx.balanceOf(address(uint160(reqB)), 2), 24 ether, "B batch 2");
        assertEq(upx.balanceOf(address(uint160(reqB)), 3), 16 ether, "B batch 3");
        assertTrue(manager.canFinalizeWithdrawRequest(reqA) && manager.canFinalizeWithdrawRequest(reqB));

        if (attackerFirst) {
            assertEq(a.close(manager, reqA), 40 ether, "A paid 40");
            assertEq(b.close(manager, reqB), 40 ether, "B paid 40");
        } else {
            assertEq(b.close(manager, reqB), 40 ether, "B paid 40");
            assertEq(a.close(manager, reqA), 40 ether, "A paid 40");
        }
        assertEq(weth.balanceOf(address(a)), 40 ether, "A WETH");
        assertEq(weth.balanceOf(address(b)), 40 ether, "B WETH");
        assertEq(weth.balanceOf(address(manager)), 0, "manager keeps nothing");
        assertEq(address(pirex).balance, 0, "Pirex paid out all 80");
    }

    /// A single request still round-trips, and only the manager can drive a holder.
    function test_patched_singleRequestAndHolderAccess() public {
        (PxETH px,, WETH9 weth, PirexETH pirex, DineroWithdrawRequestManager manager) = _deploy();
        vm.deal(address(pirex), 64 ether);
        Victim u = new Victim();
        px.mint(address(u), 64 ether);
        uint256 req = u.open(manager, px, 64 ether);
        assertEq(manager.requestAccount(req), address(u), "request owner");

        DineroCooldownHolder holder = DineroCooldownHolder(payable(address(uint160(req))));
        assertEq(holder.initialBatchId(), 1, "initial batch");
        assertEq(holder.finalBatchId(), 3, "final batch");
        vm.expectRevert(bytes("manager"));
        holder.finalizeCooldown();
        vm.expectRevert(bytes("manager"));
        holder.startCooldown(1);

        assertEq(u.close(manager, req), 64 ether, "paid 64");
        assertEq(weth.balanceOf(address(u)), 64 ether, "WETH received");
    }

    function _deploy()
        internal
        returns (PxETH px, UpxETH upx, WETH9 weth, PirexETH pirex, DineroWithdrawRequestManager manager)
    {
        px = new PxETH();
        upx = new UpxETH();
        weth = new WETH9();
        pirex = new PirexETH(px, upx);
        manager = new DineroWithdrawRequestManager(pirex, upx, px, weth);
    }

    receive() external payable {}
}
