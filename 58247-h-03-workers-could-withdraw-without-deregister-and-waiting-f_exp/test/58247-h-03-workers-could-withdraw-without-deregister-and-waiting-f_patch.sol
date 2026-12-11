// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WorkerRegistration.withdraw
// now requires `worker.deregisteredAt > 0` before the lock-period check, the fix Subsquid
// shipped in the fixes-review commit 4bcd8ee. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f.sol";

// Patch verification for finding 58247 (Subsquid H-03: withdraw without deregister).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f_exp.sol.
//
// Run: forge test --offline -vv
contract Finding58247PatchTest is Test {
    address internal constant SINK = address(0xD00d);
    uint256 internal constant BOND = 100_000 ether;
    uint256 internal constant EPOCH_LENGTH = 100;
    uint256 internal constant START_BLOCK = 176329477; // same height as the PoC

    /// Same attack, patched registry: the immediate withdraw of a never-deregistered
    /// worker reverts, so no ghost entry is planted and nothing is recorded on the sink.
    function test_patched_exploitBlocked() public {
        vm.roll(START_BLOCK);
        Exploit e = new Exploit();
        WorkerRegistration reg = e.vuln();
        MiniToken token = e.tSQD();

        vm.expectRevert(bytes("Worker is locked"));
        e.run();

        // The whole run is rolled back: no worker registered, no ghost entries,
        // no bond held, no harm recorded.
        assertEq(reg.activeWorkerCount(), 0, "no ghost entries in activeWorkerIds");
        assertEq(reg.workerIdTracker(), 0, "no worker registered");
        assertEq(token.balanceOf(address(reg)), 0, "registry holds no bond");
        assertEq(e.ghostEntries(), 0, "ghostEntries not set");
        assertEq(e.marker().balanceOf(SINK), 0, "no harm minted to SINK");
    }

    /// The intended exit still works: register, become active, deregister (which removes
    /// the worker from activeWorkerIds), serve the lock period, then withdraw the full bond.
    function test_patched_deregisterThenWithdrawAfterLock() public {
        vm.roll(START_BLOCK);
        MiniToken token = new MiniToken();
        WorkerRegistration reg = new WorkerRegistration(token, BOND, EPOCH_LENGTH);
        token.mint(address(this), BOND);
        token.approve(address(reg), type(uint256).max);

        bytes memory peerId = bytes("honest-worker");
        reg.register(peerId);
        assertEq(reg.activeWorkerCount(), 1, "worker listed");
        assertEq(token.balanceOf(address(reg)), BOND, "bond held");

        // Not yet active and never deregistered: the shortcut is closed.
        vm.expectRevert(bytes("Worker is locked"));
        reg.withdraw(peerId);

        // Registration epoch starts (176329500): the worker is active and can deregister.
        vm.roll(176329500);
        reg.deregister(peerId);
        assertEq(reg.activeWorkerCount(), 0, "deregister removes it from the active list");

        // Still active until its deregistration epoch (176329600).
        vm.expectRevert(bytes("Worker is active"));
        reg.withdraw(peerId);

        // Inactive but inside the lock period (until 176329700).
        vm.roll(176329601);
        vm.expectRevert(bytes("Worker is locked"));
        reg.withdraw(peerId);

        // Lock served: the full bond comes back.
        vm.roll(176329700);
        reg.withdraw(peerId);
        assertEq(token.balanceOf(address(this)), BOND, "full bond returned");
        assertEq(token.balanceOf(address(reg)), 0, "registry empty");
        assertEq(reg.workerBond(1), 0, "worker deleted");
        assertEq(reg.activeWorkerCount(), 0, "no ghost entry");
    }
}
