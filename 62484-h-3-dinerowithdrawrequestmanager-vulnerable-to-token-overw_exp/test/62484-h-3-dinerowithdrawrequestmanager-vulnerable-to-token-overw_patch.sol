// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): every withdrawal request gets
// its own DineroCooldownHolder that receives that request's upxETH, and finalize redeems
// only the holder's balance (the fix Notional shipped in notional-v4 PR #20). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw.sol";

// Patch verification for finding 62484 (Notional Exponent H-3, Dinero batch-ID overlap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overw_exp.sol.
//
// Run: forge test -vv   (local deploy, no fork)
contract DineroBatchOverlapPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant DEPOSIT = 50 ether;
    uint256 internal constant BATCH = 5;

    /// Same attack, patched manager: both requests still land in batch 5, but the attacker's
    /// finalize redeems only its own 50; the victim's 50 stays redeemable and is paid out.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.deal(address(exp), 2 * DEPOSIT);
        exp.run();

        WETHc weth = exp.weth();
        Victim victim = exp.victim();
        UpxETH up = exp.upxETH();
        DineroWithdrawRequestManager mgr = exp.manager();

        uint256 stolen = weth.balanceOf(SINK);
        uint256 attackerOwn = weth.balanceOf(address(exp));
        uint256 victimGot = weth.balanceOf(address(victim));

        emit log_named_decimal_uint("attacker received             ", attackerOwn, 18);
        emit log_named_decimal_uint("stolen from victim (to sink)  ", stolen, 18);
        emit log_named_decimal_uint("victim received               ", victimGot, 18);

        assertEq(stolen, 0, "nothing stolen");
        assertEq(attackerOwn, DEPOSIT, "attacker gets only its own 50");
        assertEq(victimGot, DEPOSIT, "victim gets its full 50");
        // No upxETH of the shared batch is left behind anywhere.
        assertEq(up.balanceOf(address(mgr), BATCH), 0, "manager holds no pooled upxETH");
    }

    /// Two honest users in the same batch: finalizing in either order pays each exactly its
    /// own amount, the requests are separate holders, and a request cannot be finalized twice.
    function test_patched_overlappingRequestsPaidSeparately() public {
        PxETH px = new PxETH();
        UpxETH up = new UpxETH();
        WETHc w = new WETHc();
        PirexETHMock pirex = new PirexETHMock(px, up, BATCH);
        DineroWithdrawRequestManager mgr = new DineroWithdrawRequestManager(pirex, up, px, w);
        vm.deal(address(this), 100 ether);
        (bool ok,) = address(pirex).call{value: 100 ether}("");
        require(ok, "fund");

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        px.mint(alice, 30 ether);
        px.mint(bob, 70 ether);

        vm.startPrank(alice);
        px.approve(address(mgr), 30 ether);
        uint256 reqAlice = mgr.initiateWithdraw(30 ether);
        vm.stopPrank();

        vm.startPrank(bob);
        px.approve(address(mgr), 70 ether);
        uint256 reqBob = mgr.initiateWithdraw(70 ether);
        vm.stopPrank();

        assertTrue(reqAlice != reqBob, "distinct request ids");
        address holderAlice = address(uint160(reqAlice));
        address holderBob = address(uint160(reqBob));
        assertEq(up.balanceOf(holderAlice, BATCH), 30 ether, "alice's upxETH in her holder");
        assertEq(up.balanceOf(holderBob, BATCH), 70 ether, "bob's upxETH in his holder");
        assertTrue(mgr.canFinalizeWithdrawRequest(reqAlice), "alice finalizable");

        // Bob finalizes first, then Alice.
        assertEq(mgr.finalizeWithdraw(reqBob), 70 ether, "bob claims 70");
        assertEq(mgr.finalizeWithdraw(reqAlice), 30 ether, "alice claims 30");
        assertEq(w.balanceOf(bob), 70 ether, "bob paid");
        assertEq(w.balanceOf(alice), 30 ether, "alice paid");

        // A second finalize of the same request claims nothing more.
        assertEq(mgr.finalizeWithdraw(reqAlice), 0, "no double claim");
        assertEq(w.balanceOf(alice), 30 ether, "alice unchanged");

        emit log_named_decimal_uint("bob claimed  ", w.balanceOf(bob), 18);
        emit log_named_decimal_uint("alice claimed", w.balanceOf(alice), 18);
    }

    /// Only the manager can drive a holder: nobody can redeem a request's upxETH directly.
    function test_patched_holderOnlyCallableByManager() public {
        PxETH px = new PxETH();
        UpxETH up = new UpxETH();
        WETHc w = new WETHc();
        PirexETHMock pirex = new PirexETHMock(px, up, BATCH);
        DineroWithdrawRequestManager mgr = new DineroWithdrawRequestManager(pirex, up, px, w);
        px.mint(address(this), DEPOSIT);
        px.approve(address(mgr), DEPOSIT);
        uint256 req = mgr.initiateWithdraw(DEPOSIT);

        DineroCooldownHolder holder = DineroCooldownHolder(payable(address(uint160(req))));
        vm.expectRevert(bytes("only manager"));
        holder.finalizeCooldown();
        assertEq(up.balanceOf(address(holder), BATCH), DEPOSIT, "holder keeps the request's upxETH");
    }

    receive() external payable {}
}
