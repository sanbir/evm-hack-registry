// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TaikoL1.proposeBlock requires
// strictly ascending hook addresses (taiko-mono#15492) and a TKO balance increase of exactly
// one liveness bond (taiko-mono#15486). Everything else is the vulnerable file byte-for-byte,
// including the AssignmentHook and the Exploit with the attack it runs.
import "../patch/src/test/35999-assignmenthooks-may-drain-prover-tko-when-calling-proposeblo.sol";

// Patch verification for finding 35999 (repeated assignment hook drains the prover's TKO).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35999-assignmenthooks-may-drain-prover-tko-when-calling-proposeblo_exp.sol.
//
// Run offline: forge test --offline -vv
contract AssignmentHookPatchTest is Test {
    address constant PROVER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    bytes32 constant DIGEST = 0xd80bab8f9f3df0f1b5d9530e049de88535ffe8578bb7b02d0aac2c716e5e7eb5;
    bytes32 constant R = 0xa8c0cdd93c6a6c2bf49a109af58552aba1ffcadc146aa88de83170d079d47a19;
    bytes32 constant S = 0x10a13eaf88cfd8b938aa66b8e0d8ec633c76b30eee49887c414487d98a20ffe8;

    /// Same attack, patched TaikoL1: the second copy of the hook reverts, so no TKO moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Tko tko = e.tko();
        address hook = address(e.hook());
        address taiko = address(e.taiko());
        vm.prank(PROVER);
        tko.approve(hook, 500 ether);

        vm.expectRevert(TaikoL1.L1_INVALID_HOOK.selector);
        e.run();

        assertEq(tko.balanceOf(PROVER), 500 ether, "prover keeps all 500 TKO");
        assertEq(tko.balanceOf(taiko), 0, "TaikoL1 received nothing");
        assertEq(tko.balanceOf(address(e)), 5 ether, "proposer paid no fees");
        assertEq(tko.allowance(PROVER, hook), 500 ether, "prover approval untouched");
    }

    /// An honest proposal with one assignment hook still pulls exactly one bond and pays the fee.
    function test_patched_singleHookPullsOneBond() public {
        (Tko tko, AssignmentHook hook, TaikoL1 taiko) = _deploy();

        TaikoL1.HookCall[] memory one = new TaikoL1.HookCall[](1);
        one[0].hook = address(hook);
        taiko.proposeBlock(one, 27, R, S);

        assertEq(tko.balanceOf(address(taiko)), 100 ether, "exactly one bond");
        assertEq(tko.balanceOf(PROVER), 401 ether, "prover paid one bond, received one fee");
        assertEq(tko.balanceOf(address(this)), 4 ether, "proposer paid one fee");
    }

    /// The strict balance check: two distinct hooks that both pull a bond are rejected,
    /// because TaikoL1 would receive 200 TKO instead of exactly one 100 TKO bond.
    function test_patched_overpaymentByDistinctHooksRejected() public {
        (Tko tko, AssignmentHook hookA, TaikoL1 taiko) = _deploy();
        AssignmentHook hookB = new AssignmentHook(tko, 100 ether, 1 ether, PROVER, DIGEST);
        vm.prank(PROVER);
        tko.approve(address(hookB), 500 ether);
        tko.approve(address(hookB), 5 ether);

        (address lo, address hi) = address(hookA) < address(hookB)
            ? (address(hookA), address(hookB))
            : (address(hookB), address(hookA));
        TaikoL1.HookCall[] memory two = new TaikoL1.HookCall[](2);
        two[0].hook = lo;
        two[1].hook = hi;

        vm.expectRevert(TaikoL1.L1_LIVENESS_BOND_NOT_RECEIVED.selector);
        taiko.proposeBlock(two, 27, R, S);
        assertEq(tko.balanceOf(PROVER), 500 ether, "prover keeps all 500 TKO");
        assertEq(tko.balanceOf(address(taiko)), 0, "TaikoL1 stays empty");
    }

    function _deploy() internal returns (Tko tko, AssignmentHook hook, TaikoL1 taiko) {
        tko = new Tko();
        hook = new AssignmentHook(tko, 100 ether, 1 ether, PROVER, DIGEST);
        taiko = new TaikoL1(tko, 100 ether);
        tko.mint(PROVER, 500 ether);
        tko.mint(address(this), 5 ether);
        vm.prank(PROVER);
        tko.approve(address(hook), 500 ether);
        tko.approve(address(hook), 5 ether);
    }
}
