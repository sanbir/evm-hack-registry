// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Aztec Connect RollupProcessorV3 drain (Jun 2026).
//
// The fix (patch/fix.diff): processDepositsAndWithdrawals() settles every decoded tx slot
// that decodeProof() hashed into the proof (whole inner-rollup chunks), instead of stopping
// after the caller-chosen `numRealTxs`. A deposit placed in a proven slot past `numRealTxs`
// is then checked against the depositor's L1 pending balance like any other deposit.
// The patched runtime in patch/runtime/<address>.hex is the patched RollupProcessorV3 source
// compiled with the on-chain contract's exact settings, immutables carried over; it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. The proxy at ROLLUP delegatecalls into that implementation.
//
// Run offline: _shared/run_poc.sh 2026-06-AztecConnect_exp --match-path test/AztecConnect_patch.sol -vv

interface IRollupProcessorV3 {
    function depositPendingFunds(uint256 _assetId, uint256 _amount, address _owner, bytes32 _proofHash)
        external
        payable;
    function userPendingDeposits(uint256 _assetId, address _owner) external view returns (uint256);
    function rollupStateHash() external view returns (bytes32);
    function getDataSize() external view returns (uint256);
}

contract AztecConnectPatchTest is Test {
    address internal constant ROLLUP = 0xFF1F2B4ADb9dF6FC8eAFecDcbF96A2B351680455; // proxy (holds the funds)
    address internal constant IMPL = 0x7d657Ddcf7e2A5fD118dC8A6dDc3dC308AdC2728; // RollupProcessorV3 logic
    address internal constant ATTACKER = 0x0F18D8b44a740272f0be4d08338d2b165b7EdD17;
    string internal constant CALLDATA = "src/test/2026-06/aztecconnect_calldata.txt";
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x7d657ddcf7e2a5fd118dc8a6ddc3dc308adc2728.hex";
    uint256 internal constant N = 14;
    uint256 internal constant ETH_ASSET_ID = 0;
    bytes4 internal constant INSUFFICIENT_DEPOSIT = 0x8e8af4f9; // INSUFFICIENT_DEPOSIT()
    bytes4 internal constant INCORRECT_STATE_HASH = 0x34fddf40; // INCORRECT_STATE_HASH(bytes32,bytes32)

    // Field offsets inside `proofData` (which starts 100 bytes into processRollup calldata).
    // Slot 1 of rollup 13277 is an encoded deposit starting at 4552 + 129 (after the slot-0 account tx).
    uint256 internal constant OFF_NUM_REAL = 0x11c0; // numRealTxs (uint32, top 4 bytes of the word)
    uint256 internal constant OFF_SLOT1 = 4552 + 129;
    uint256 internal constant OFF_SLOT1_VALUE = OFF_SLOT1 + 129; // publicValue (uint256)
    uint256 internal constant OFF_SLOT1_OWNER = OFF_SLOT1 + 161; // publicOwner (20 bytes)

    IRollupProcessorV3 internal constant RP = IRollupProcessorV3(ROLLUP);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_300_000);
        vm.label(ROLLUP, "RollupProcessorV3 proxy");
        vm.label(IMPL, "RollupProcessorV3 impl");
        vm.label(ATTACKER, "attacker");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _rollups() internal returns (bytes[] memory cds) {
        cds = new bytes[](N);
        for (uint256 i = 0; i < N; i++) {
            cds[i] = vm.parseBytes(vm.readLine(CALLDATA));
        }
        vm.closeFile(CALLDATA);
    }

    /// External hop so vm.expectRevert can match the revert data of a raw processRollup call.
    function submit(bytes memory cd) external {
        (bool ok, bytes memory ret) = ROLLUP.call(cd);
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }

    function _pd(bytes memory cd, uint256 off) internal pure returns (uint256 v) {
        assembly {
            v := mload(add(cd, add(0x20, add(100, off))))
        }
    }

    function _slot1Deposit(bytes memory cd) internal pure returns (address owner, uint256 value) {
        value = _pd(cd, OFF_SLOT1_VALUE);
        owner = address(uint160(_pd(cd, OFF_SLOT1_OWNER) >> 96));
    }

    function _setNumRealTxs(bytes memory cd, uint32 n) internal pure {
        assembly {
            let p := add(cd, add(0x20, add(100, 0x11c0)))
            let w := and(mload(p), 0x00000000ffffffffffffffffffffffffffffffffffffffffffffffffffffffff)
            mstore(p, or(w, shl(224, n)))
        }
    }

    /// Control: on the original logic the 14 captured rollups drain the vault's ETH.
    function test_vulnerable_vaultDrained() public {
        bytes[] memory cds = _rollups();
        uint256 vaultBefore = ROLLUP.balance;
        uint256 attackerBefore = ATTACKER.balance;
        for (uint256 i = 0; i < N; i++) {
            (bool ok,) = ROLLUP.call(cds[i]);
            require(ok, "vulnerable replay failed");
        }
        uint256 gained = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: vault ETH before", vaultBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault ETH after", ROLLUP.balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker ETH gained", gained, 18);
        assertGt(gained, 900 ether, "vulnerable vault should be drained");
        assertEq(ROLLUP.balance, 0, "vault emptied");
    }

    /// Patched: the first mint rollup reverts when its slot-1 deposit is settled, so no unbacked
    /// note is ever accepted; every later rollup is built on that missing state and fails too.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        bytes[] memory cds = _rollups();
        uint256 vaultBefore = ROLLUP.balance;
        uint256 attackerBefore = ATTACKER.balance;
        bytes32 stateBefore = RP.rollupStateHash();
        (address owner, uint256 value) = _slot1Deposit(cds[0]);
        emit log_named_address("patched: slot-1 deposit owner", owner);
        emit log_named_decimal_uint("patched: slot-1 deposit value", value, 18);
        emit log_named_decimal_uint("patched: owner's pending ETH deposit", RP.userPendingDeposits(ETH_ASSET_ID, owner), 18);

        // rollup 13277 (the unbacked 908.99 ETH mint), unchanged calldata, numRealTxs still 1
        vm.expectRevert(abi.encodeWithSelector(INSUFFICIENT_DEPOSIT));
        this.submit(cds[0]);

        // the other 13 rollups chain on the state 13277 would have produced
        uint256 failed = 1;
        for (uint256 i = 1; i < N; i++) {
            (bool ok, bytes memory ret) = ROLLUP.call(cds[i]);
            if (!ok && bytes4(ret) == INCORRECT_STATE_HASH) failed++;
        }
        emit log_named_uint("patched: rollups rejected (of 14)", failed);
        emit log_named_decimal_uint("patched: vault ETH after", ROLLUP.balance, 18);
        emit log_named_decimal_uint("patched: attacker ETH gained", ATTACKER.balance - attackerBefore, 18);
        assertEq(failed, N, "every rollup in the chain is rejected (13277 INSUFFICIENT_DEPOSIT, rest INCORRECT_STATE_HASH)");
        assertEq(ROLLUP.balance, vaultBefore, "vault keeps all its ETH");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(RP.rollupStateHash(), stateBefore, "no rollup state accepted");
    }

    /// A real L1 deposit of `value` ETH by `owner`, i.e. the state depositPendingFunds() leaves:
    /// the ETH sits in the vault and userPendingDeposits[ETH][owner] records it. At this block the
    /// deprecated contract is capped and depositPendingFunds() itself reverts PENDING_CAP_SURPASSED(),
    /// so the pending balance is written directly (slot found from the getter's storage read).
    function _fundPendingDeposit(address owner, uint256 value) internal {
        vm.record();
        RP.userPendingDeposits(ETH_ASSET_ID, owner);
        (bytes32[] memory reads,) = vm.accesses(ROLLUP);
        bytes32 slot;
        for (uint256 i = 0; i < 1024 && slot == bytes32(0); i++) {
            bytes32 cand = keccak256(abi.encode(owner, keccak256(abi.encode(ETH_ASSET_ID, i))));
            for (uint256 j = 0; j < reads.length; j++) {
                if (reads[j] == cand) slot = cand;
            }
        }
        require(slot != bytes32(0), "userPendingDeposits slot not found");
        vm.store(ROLLUP, slot, bytes32(value));
        vm.deal(ROLLUP, ROLLUP.balance + value);
        assertEq(RP.userPendingDeposits(ETH_ASSET_ID, owner), value, "deposit is pending on L1");
    }

    /// Patched: the same rollup is accepted once its slot-1 deposit is really backed by an L1
    /// pending deposit; settlement consumes exactly that pending balance even though the
    /// captured calldata still says numRealTxs = 1.
    function test_patched_backedDepositStillSettles() public {
        _applyPatch();
        bytes[] memory cds = _rollups();
        (address owner, uint256 value) = _slot1Deposit(cds[0]);
        uint256 dataSizeBefore = RP.getDataSize();

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSignature("PENDING_CAP_SURPASSED()"));
        RP.depositPendingFunds{value: 0}(ETH_ASSET_ID, 0, owner, bytes32(0));

        _fundPendingDeposit(owner, value);
        uint256 vaultFunded = ROLLUP.balance;

        this.submit(cds[0]); // numRealTxs = 1, as captured

        emit log_named_decimal_uint("patched: pending ETH deposit after rollup", RP.userPendingDeposits(ETH_ASSET_ID, owner), 18);
        emit log_named_decimal_uint("patched: vault ETH after rollup", ROLLUP.balance, 18);
        assertEq(RP.userPendingDeposits(ETH_ASSET_ID, owner), 0, "the backed deposit is settled");
        assertGt(RP.getDataSize(), dataSizeBefore, "rollup accepted");
        assertEq(ROLLUP.balance, vaultFunded, "the deposited ETH stays in the vault, now backing the L2 note");
    }

    /// Patched: settlement no longer depends on `numRealTxs`. With the honest count (2) the same
    /// unbacked rollup still reverts, and with a backed deposit it is accepted.
    function test_patched_honestCountSameResult() public {
        _applyPatch();
        bytes[] memory cds = _rollups();
        _setNumRealTxs(cds[0], 2);
        vm.expectRevert(abi.encodeWithSelector(INSUFFICIENT_DEPOSIT));
        this.submit(cds[0]);

        (address owner, uint256 value) = _slot1Deposit(cds[0]);
        _fundPendingDeposit(owner, value);
        this.submit(cds[0]);
        assertEq(RP.userPendingDeposits(ETH_ASSET_ID, owner), 0, "the backed deposit is settled");
    }
}
