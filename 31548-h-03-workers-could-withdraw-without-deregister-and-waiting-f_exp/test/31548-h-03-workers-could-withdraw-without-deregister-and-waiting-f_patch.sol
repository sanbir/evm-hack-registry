// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WorkerRegistration.withdraw
// requires `deregisteredAt > 0` before the elapsed-lock check, the fix Subsquid shipped in
// commit 2e169f2 ("Post audit changes"). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/31548-h-03-workers-could-withdraw-without-deregister-and-waiting-f.sol";

// Patch verification for finding 31548 (Pashov H-03, withdraw without deregister).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31548-h-03-workers-could-withdraw-without-deregister-and-waiting-f_exp.sol.
//
// Run: cd 31548-h-03-workers-could-withdraw-without-deregister-and-waiting-f_exp && forge test --offline -vv
contract WorkerWithdrawPatchTest is Test {
    uint256 constant BLOCK = 176329477; // the finding's own vm.roll
    uint256 constant BOND = 1000e18;
    uint256 constant WORKERS_SLOT = 2; // mapping(uint256 => Worker) workers (forge inspect storage-layout)

    /// Same attack, patched code: the first withdraw reverts with "Worker is locked", so the
    /// whole run() unwinds. No bond comes back early and no ghost id is left behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.roll(BLOCK);
        MiniToken sqd = e.tSQD();
        WorkerRegistration reg = e.reg();

        vm.expectRevert(bytes("Worker is locked"));
        e.run();

        assertEq(reg.activeWorkerCount(), 0, "no ghost ids in activeWorkerIds");
        assertEq(reg.workerIds(bytes("worker-1")), 0, "no worker registered");
        assertEq(sqd.balanceOf(address(e)), BOND, "attacker balance untouched (run rolled back)");
        assertEq(sqd.balanceOf(address(reg)), 0, "registry holds nothing");
    }

    /// The bypass itself, outside the atomic run(): a freshly registered (not yet active)
    /// worker can no longer pull its bond back without deregistering. The bond stays locked
    /// and the struct is not deleted.
    function test_patched_registerThenWithdrawStaysLocked() public {
        (MiniToken sqd, WorkerRegistration reg) = _deploy();
        vm.roll(BLOCK);
        reg.register(bytes("worker-1"));

        vm.expectRevert(bytes("Worker is locked"));
        reg.withdraw(bytes("worker-1"));

        assertEq(sqd.balanceOf(address(reg)), BOND, "bond stays in the registry");
        assertEq(sqd.balanceOf(address(this)), 0, "nothing returned early");
        (address creator,, uint256 bond,,) = reg.workers(1);
        assertEq(creator, address(this), "worker struct kept");
        assertEq(bond, BOND, "bond recorded");
    }

    /// Honest flow still works: a deregistered worker is locked until deregisteredAt +
    /// lockPeriod(), then withdraws its full bond. The reduction has no deregister(); the
    /// audited deregister() sets deregisteredAt = nextEpoch(), which we write with vm.store
    /// (registeredAt, packed in the low 128 bits of the same slot, is preserved).
    function test_patched_deregisteredWorkerWithdrawsAfterLock() public {
        (MiniToken sqd, WorkerRegistration reg) = _deploy();
        vm.roll(BLOCK);
        reg.register(bytes("worker-1"));

        // Worker becomes active at registeredAt = BLOCK + 1000, then deregisters.
        vm.roll(BLOCK + 1000);
        uint128 deregisteredAt = reg.nextEpoch(); // BLOCK + 2000, what deregister() would set
        _setDeregisteredAt(address(reg), 1, deregisteredAt);
        (,,, uint128 registeredAt, uint128 storedDereg) = reg.workers(1);
        assertEq(registeredAt, BLOCK + 1000, "registeredAt preserved");
        assertEq(storedDereg, deregisteredAt, "deregisteredAt set");

        // Still active until deregisteredAt, then locked for lockPeriod().
        vm.roll(deregisteredAt + 1);
        vm.expectRevert(bytes("Worker is locked"));
        reg.withdraw(bytes("worker-1"));

        vm.roll(uint256(deregisteredAt) + reg.lockPeriod());
        reg.withdraw(bytes("worker-1"));
        assertEq(sqd.balanceOf(address(this)), BOND, "full bond returned after the lock");
        assertEq(sqd.balanceOf(address(reg)), 0, "registry empty");
        (address creator,,,,) = reg.workers(1);
        assertEq(creator, address(0), "worker struct deleted on withdraw");
    }

    function _deploy() internal returns (MiniToken sqd, WorkerRegistration reg) {
        sqd = new MiniToken("Subsquid", "SQD");
        reg = new WorkerRegistration(address(sqd));
        sqd.mint(address(this), BOND);
        sqd.approve(address(reg), type(uint256).max);
    }

    /// Worker struct: creator (+0), peerId (+1), bond (+2), registeredAt | deregisteredAt (+3).
    function _setDeregisteredAt(address reg, uint256 workerId, uint128 value) internal {
        bytes32 slot = bytes32(uint256(keccak256(abi.encode(workerId, WORKERS_SLOT))) + 3);
        uint256 word = uint256(vm.load(reg, slot));
        word = (word & type(uint128).max) | (uint256(value) << 128);
        vm.store(reg, slot, bytes32(word));
    }
}
