// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVaultLib.validateWithdrawalCredentials
// now increments ownerToNode[nodeOwner].activeValidatorCount after storing the ACTIVE
// validator, the line Karak shipped. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a.sol";

// Patch verification for finding 38491 (Karak H-03, activeValidatorCount never increased).
// The control (the snapshot underflows on the original code) is the PoC's own test,
// test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38491PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant STAKE = 32 ether;

    function _proof(uint64 index) internal pure returns (NativeVaultLib.ValidatorFieldsProof memory) {
        return NativeVaultLib.ValidatorFieldsProof({validatorProof: NativeVaultLib.ValidatorProof({validatorIndex: index})});
    }

    function _one(bytes32 pk, uint256 bal) internal pure returns (NativeVault.BalanceProof[] memory a) {
        a = new NativeVault.BalanceProof[](1);
        a[0] = NativeVault.BalanceProof({validatorPubkeyHash: pk, newBalanceWei: bal});
    }

    /// Same run, patched vault: the victim's validator is counted, its snapshot completes,
    /// so the exploit's check that the counter stayed 0 fails and nothing is marked frozen.
    /// Then the victim's exact sequence on the same vault: the 32 ETH is credited.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NativeVault vault = e.vault();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("precondition: activeValidatorCount must stay 0"));
        e.run();

        // The run was rolled back: no frozen ETH marked at the sink.
        assertEq(marker.balanceOf(SINK), 0, "nothing frozen");
        assertEq(marker.totalSupply(), 0, "no marker minted");
        assertFalse(e.dosConfirmed(), "no underflow recorded");

        // The victim's sequence (register 32 ETH validator, snapshot, prove balance) now completes.
        address victimOwner = address(uint160(uint256(keccak256("karak.victim.owner"))));
        address victimNode = address(uint160(uint256(keccak256("karak.victim.node"))));
        bytes32 pk = keccak256("validator.pubkey.victim");
        vault.registerNode(victimOwner, victimNode);
        vault.validateWithdrawalCredentials(victimOwner, pk, uint64(block.timestamp), STAKE, _proof(777));
        assertEq(vault.activeValidatorCount(victimOwner), 1, "validator counted");

        vault.startSnapshot(victimOwner);
        vault.validateSnapshotProofs(victimOwner, _one(pk, STAKE)); // no Panic(0x11)

        assertEq(vault.currentSnapshotTimestamp(victimOwner), 0, "snapshot finished, node not stuck");
        assertEq(vault.creditedNodeETH(victimOwner), STAKE, "32 ETH credited");
        emit log_named_uint("patched victim activeValidatorCount", vault.activeValidatorCount(victimOwner));
        emit log_named_uint("patched victim creditedNodeETH (wei)", vault.creditedNodeETH(victimOwner));
    }

    /// Several validators: the snapshot waits for one proof per active validator, an
    /// empty proof batch no longer finalizes (no double credit), and a validator that
    /// exits (balance 0) is decremented so the next snapshot expects one fewer proof.
    function test_patched_snapshotCountsEveryValidator() public {
        NativeVault vault = new NativeVault();
        address owner = address(0xA11CE);
        vault.registerNode(owner, address(0xB0B));
        bytes32 pk1 = keccak256("v1");
        bytes32 pk2 = keccak256("v2");
        vault.validateWithdrawalCredentials(owner, pk1, uint64(block.timestamp), STAKE, _proof(1));
        vault.validateWithdrawalCredentials(owner, pk2, uint64(block.timestamp), STAKE, _proof(2));
        assertEq(vault.activeValidatorCount(owner), 2, "two validators counted");

        vault.startSnapshot(owner);
        // An empty batch must not finalize: the snapshot still expects 2 proofs.
        vault.validateSnapshotProofs(owner, new NativeVault.BalanceProof[](0));
        assertEq(vault.creditedNodeETH(owner), 0, "empty batch credits nothing");
        assertTrue(vault.currentSnapshotTimestamp(owner) != 0, "still in progress");

        // One proof: still in progress.
        vault.validateSnapshotProofs(owner, _one(pk1, STAKE));
        assertTrue(vault.currentSnapshotTimestamp(owner) != 0, "one proof left");
        assertEq(vault.creditedNodeETH(owner), 0, "not yet credited");

        // Second proof, validator 2 has exited (balance 0): finalizes, count drops to 1.
        vault.validateSnapshotProofs(owner, _one(pk2, 0));
        assertEq(vault.currentSnapshotTimestamp(owner), 0, "finalized");
        assertEq(vault.creditedNodeETH(owner), 2 * STAKE, "credited the snapshot balance once");
        assertEq(vault.activeValidatorCount(owner), 1, "exited validator decremented");

        // A third proof after finalization is rejected: no snapshot in progress.
        vm.expectRevert(bytes("no snapshot in progress"));
        vault.validateSnapshotProofs(owner, _one(pk1, STAKE));

        // Next snapshot needs exactly one proof (the remaining active validator).
        vm.warp(block.timestamp + 1 days);
        vault.startSnapshot(owner);
        vault.validateSnapshotProofs(owner, _one(pk1, STAKE));
        assertEq(vault.currentSnapshotTimestamp(owner), 0, "second snapshot finalized with 1 proof");
        assertEq(vault.creditedNodeETH(owner), 4 * STAKE, "second snapshot credited");
    }
}
