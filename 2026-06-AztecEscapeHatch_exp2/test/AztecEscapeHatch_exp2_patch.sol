// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Aztec escape-hatch exploit, variant 2 (unconstrained inner proof_id).
//
// The fix (patch/fix.diff): RollupProcessor.processRollupProof() reverts when a proof declares
// rollup size 0 (the standalone escape hatch circuit) and its inner transaction's proof_id is not 0.
// The escape hatch circuit only proves a join-split, but publishes proof_id with
// `public_witness_ct(&composer, 0)`, which is not constrained; proof_id = 1 made
// processDepositsAndWithdrawals() skip debiting the public input that funded the output note.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with the
// on-chain compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-06-AztecEscapeHatch_exp2 --match-path test/AztecEscapeHatch_exp2_patch.sol -vv

interface IRollupProcessorV2Patch {
    function escapeHatch(bytes calldata proofData, bytes calldata signatures, bytes calldata viewingKeys) external;
    function getEscapeHatchStatus() external view returns (bool isOpen, uint256 blocksRemaining);
    function getUserPendingDeposit(uint256 assetId, address userAddress) external view returns (uint256);
    function dataRoot() external view returns (bytes32);
    function dataSize() external view returns (uint256);
    function nextRollupId() external view returns (uint256);
}

interface IERC20BalancePatch {
    function balanceOf(address account) external view returns (uint256);
}

contract AztecEscapeHatchExp2PatchTest is Test {
    address constant ROLLUP_ADDR = 0x737901bea3eeb88459df9ef1BE8fF3Ae1B42A2ba;
    IRollupProcessorV2Patch constant ROLLUP = IRollupProcessorV2Patch(ROLLUP_ADDR);
    IERC20BalancePatch constant DAI = IERC20BalancePatch(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    address constant FAKE_INPUT_OWNER = 0x1111111111111111111111111111111111111111;
    address constant RECEIVER = 0x2222222222222222222222222222222222222222;

    string constant PROOFS = "src/test/2026-06/aztec_escape_hatch_proofs.txt";
    string constant PATCHED_RUNTIME = "patch/runtime/0x737901bea3eeb88459df9ef1be8ff3ae1b42a2ba.hex";

    uint256 constant ASSET_DAI = 1;
    uint256 constant AMOUNT = 150_000 ether;

    // Proof field indexes (32-byte words), as in test/AztecEscapeHatch_exp2.sol.
    uint256 constant ROLLUP_ID = 0;
    uint256 constant DATA_START_INDEX = 2;
    uint256 constant OLD_DATA_ROOT = 3;
    uint256 constant NEW_DATA_ROOT = 4;
    uint256 constant OLD_NULL_ROOT = 5;
    uint256 constant OLD_ROOT_ROOT = 7;
    uint256 constant INNER_PROOF_ID = 14;

    bytes fakeDepositProof; // proof_id = 1, public_input = 150,000 DAI from 0x1111.. (never deposited)
    bytes withdrawProof; // proof_id = 0, public_output = 150,000 DAI to 0x2222.., spends the forged note

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_295_800);
        fakeDepositProof = vm.parseBytes(vm.readLine(PROOFS));
        withdrawProof = vm.parseBytes(vm.readLine(PROOFS));
        vm.closeFile(PROOFS);
        vm.label(ROLLUP_ADDR, "Aztec RollupProcessorV2");
        vm.label(address(DAI), "DAI");
        vm.label(RECEIVER, "counterfeit receiver");
    }

    function _applyPatch() internal {
        vm.etch(ROLLUP_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _word(bytes memory proof, uint256 field) internal pure returns (uint256 v) {
        assembly {
            v := mload(add(proof, add(0x20, mul(field, 0x20))))
        }
    }

    /// Same setup as the PoC: point the rollup's roots/size/id at the proof's starting state.
    function _alignRollupStateTo(bytes memory proof) internal {
        vm.store(ROLLUP_ADDR, bytes32(uint256(1)), bytes32(_word(proof, OLD_DATA_ROOT)));
        vm.store(ROLLUP_ADDR, bytes32(uint256(2)), bytes32(_word(proof, OLD_NULL_ROOT)));
        vm.store(ROLLUP_ADDR, bytes32(uint256(3)), bytes32(_word(proof, OLD_ROOT_ROOT)));
        vm.store(ROLLUP_ADDR, bytes32(uint256(4)), bytes32(_word(proof, DATA_START_INDEX)));
        vm.store(ROLLUP_ADDR, bytes32(uint256(5)), bytes32(_word(proof, ROLLUP_ID)));
    }

    /// Control: on the original code the two escape proofs pay 150,000 DAI the rollup never received.
    function test_vulnerable_forgedNoteWithdrawsDai() public {
        _alignRollupStateTo(fakeDepositProof);
        uint256 rollupBefore = DAI.balanceOf(ROLLUP_ADDR);
        uint256 receiverBefore = DAI.balanceOf(RECEIVER);

        ROLLUP.escapeHatch(fakeDepositProof, "", "");
        assertEq(ROLLUP.dataSize(), 2, "forged note inserted");
        assertEq(ROLLUP.getUserPendingDeposit(ASSET_DAI, FAKE_INPUT_OWNER), 0, "no deposit was ever debited");
        ROLLUP.escapeHatch(withdrawProof, "", "");

        emit log_named_decimal_uint("vulnerable: receiver gained (DAI)", DAI.balanceOf(RECEIVER) - receiverBefore, 18);
        emit log_named_decimal_uint("vulnerable: rollup lost (DAI)", rollupBefore - DAI.balanceOf(ROLLUP_ADDR), 18);
        assertEq(DAI.balanceOf(RECEIVER) - receiverBefore, AMOUNT, "150,000 DAI withdrawn");
        assertEq(rollupBefore - DAI.balanceOf(ROLLUP_ADDR), AMOUNT, "rollup drained by 150,000 DAI");
    }

    /// Same attack against the patched code: the proof_id = 1 proof is refused, no forged note,
    /// and the withdrawal proof that would spend it no longer matches the rollup state.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _alignRollupStateTo(fakeDepositProof);
        (bool isOpen,) = ROLLUP.getEscapeHatchStatus();
        assertTrue(isOpen, "escape hatch window is open at the fork block");
        uint256 rollupBefore = DAI.balanceOf(ROLLUP_ADDR);
        uint256 receiverBefore = DAI.balanceOf(RECEIVER);
        bytes32 rootBefore = ROLLUP.dataRoot();

        vm.expectRevert(bytes("Rollup Processor: ESCAPE_HATCH_PROOF_ID_NOT_ZERO"));
        ROLLUP.escapeHatch(fakeDepositProof, "", "");
        assertEq(ROLLUP.dataRoot(), rootBefore, "forged note not inserted");
        assertEq(ROLLUP.dataSize(), 0, "data tree unchanged");
        assertEq(ROLLUP.nextRollupId(), 0, "no rollup committed");

        vm.expectRevert(bytes("Rollup Processor: INCORRECT_DATA_START_INDEX"));
        ROLLUP.escapeHatch(withdrawProof, "", "");

        emit log_named_decimal_uint("patched: rollup DAI before", rollupBefore, 18);
        emit log_named_decimal_uint("patched: rollup DAI after", DAI.balanceOf(ROLLUP_ADDR), 18);
        assertEq(DAI.balanceOf(RECEIVER), receiverBefore, "receiver gains nothing");
        assertEq(DAI.balanceOf(ROLLUP_ADDR), rollupBefore, "rollup keeps its DAI");
    }

    /// A proof_id = 0 escape-hatch withdrawal is still verified and settled by the patched code:
    /// from the state the second proof starts from, it pays out its public output as before.
    function test_patched_proofIdZeroEscapeWithdrawalStillSettles() public {
        _applyPatch();
        _alignRollupStateTo(withdrawProof);
        assertEq(_word(withdrawProof, INNER_PROOF_ID), 0, "join-split proof id");
        uint256 receiverBefore = DAI.balanceOf(RECEIVER);

        ROLLUP.escapeHatch(withdrawProof, "", "");

        emit log_named_decimal_uint("patched: proof_id 0 withdrawal paid (DAI)", DAI.balanceOf(RECEIVER) - receiverBefore, 18);
        assertEq(DAI.balanceOf(RECEIVER) - receiverBefore, AMOUNT, "public output settled");
        assertEq(ROLLUP.dataRoot(), bytes32(_word(withdrawProof, NEW_DATA_ROOT)), "roots committed");
        assertEq(ROLLUP.nextRollupId(), _word(withdrawProof, ROLLUP_ID) + 1, "rollup committed");
    }

    /// The guard only looks at proof_id: the forged proof relabelled with proof_id = 0 passes it and
    /// reaches the verifier, which rejects it because proof_id is bound into the proof.
    function test_patched_proofIdZeroPassesGuardToVerifier() public {
        _applyPatch();
        _alignRollupStateTo(fakeDepositProof);
        bytes memory relabelled = fakeDepositProof;
        assembly {
            mstore(add(relabelled, add(0x20, mul(14, 0x20))), 0)
        }
        vm.expectRevert(bytes("proof verification failed"));
        ROLLUP.escapeHatch(relabelled, "", "");
        assertEq(ROLLUP.dataSize(), 0, "nothing committed");
    }
}
