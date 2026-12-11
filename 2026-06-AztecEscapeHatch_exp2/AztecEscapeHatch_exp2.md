# Aztec Escape-Hatch Exploit (variant 2) — Unconstrained Inner `proof_id` Witness

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [RollupProcessor](sources/RollupProcessor_737901).

---

## Key info

| | |
|---|---|
| **Loss** | educational reproduction (the Connect contracts were already drained via exp1); disclosure Jun 22 2026 |
| **Vulnerable contract** | Aztec `RollupProcessor` `0x737901be…` + `escape_hatch_circuit.cpp` |
| **Chain / block / date** | Ethereum mainnet / fork 25,295,800 / Jun 22, 2026 |
| **Bug class** | Unconstrained ZK witness — the escape-hatch circuit publishes the inner `proof_id` via `public_witness_ct(&composer, 0)` which makes the value public but does **not constrain it to 0**; a prover can set `proof_id = 1` while still proving a join-split funded by a public input. |

---

## TL;DR

Per the embedded root cause: `escape_hatch_circuit.cpp` publishes the inner proof id with
`public_witness_ct(&composer, 0); // proof_id`. `public_witness_ct()` makes the value public but **does
not constrain it to 0**. A prover can therefore publish `proof_id = 1` while still proving a join-split
with `public_input > 0` and output notes funded by that public input. `RollupProcessor.
processDepositsAndWithdrawals()` settles public deposits/withdrawals only when
`proofId == 0 && (publicInput != 0 || publicOutput != 0)` — so `proof_id = 1` skips settlement while the
funded output notes are still honoured.

---

## Root cause

An **unconstrained public witness** for `proof_id` in the escape-hatch circuit: the prover can choose
any `proof_id`, decoupling the "fund output notes" path from the "settle deposits" path.

---

## Diagrams

```mermaid
flowchart TD
    P["escape_hatch_circuit: public_witness_ct(proof_id) — NOT constrained to 0"] --> CH["prover sets proof_id = 1, funds output notes via public_input"]
    CH --> RP["RollupProcessor settles only if proofId==0 → skipped"]
    RP --> OUT(["output notes honoured, deposit settlement skipped → unbacked"])

    style P fill:#fff3e0,stroke:#ef6c00
    style RP fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. Use `constant_ct(0)` (constrained) instead of `public_witness_ct(0)` for `proof_id`.
2. Settlement should not branch on `proof_id`; fund/settle paths must be jointly constrained.
3. Circuit-level audit of every `public_witness_ct` for missing constraints.

---

## Fix

**Require inner proof id 0 on escape-hatch proofs.** `processRollupProof()` now reads two public
inputs before the proof is verified: the rollup size and the first inner transaction's `proof_id`.
A rollup size of 0 means the proof comes from the standalone escape hatch circuit, and such a proof
is refused unless its `proof_id` is 0. Proofs from the regular rollup circuits (sizes 1 and up) are
not affected, and nothing else changes: no storage, no interface, and `escapeHatch()` stays open to
anyone in its block window.

```diff
         bytes memory signatures,
         bytes calldata /*viewingKeys*/
     ) internal {
+        // The escape hatch circuit (rollup size 0) only proves a join-split but leaves the inner proof id unconstrained.
+        uint256 rollupSize;
+        uint256 innerProofId;
+        assembly {
+            rollupSize := mload(add(proofData, 0x40)) // public input 1
+            innerProofId := mload(add(proofData, 0x1e0)) // public input 14: first inner tx's proof id
+        }
+        require(rollupSize != 0 || innerProofId == 0, 'Rollup Processor: ESCAPE_HATCH_PROOF_ID_NOT_ZERO');
         uint256 numTxs = verifyProofAndUpdateState(proofData);
         processDepositsAndWithdrawals(proofData, numTxs, signatures);
     }
```

**Why it stops the exploit.** The first escape proof declares rollup size 0 and publishes
`proof_id = 1` next to `public_input = 150,000 DAI`. On the original contract it verified, its
output note went into the data tree, and `processDepositsAndWithdrawals()` skipped the deposit
check because it only settles `proof_id == 0`. With the patch that call reverts with
`ESCAPE_HATCH_PROOF_ID_NOT_ZERO` before the verifier runs. No roots are written, so the forged note
never exists. The second proof, which spends that note, then fails with
`INCORRECT_DATA_START_INDEX` because the rollup is not in the state it was built against. The
receiver gets 0 DAI and the rollup keeps its 150,095.70 DAI. Relabelling the forged proof as
`proof_id = 0` gets it past the guard, but the verifier then rejects it (`proof verification
failed`): the circuit binds the published value into the proof. A proof that really has
`proof_id = 0` and a public input goes through the normal deposit check.

**Provenance.** Derived. This bug was disclosed after the June 2026 incident
([disclosure](https://x.com/ivanbogatyy/status/2069159603942596830)), and no fix shipped:
Aztec Labs' [incident report](https://aztec-labs.com/blog/aztec-2-incident.html) says the
contract is immutable and admin control was renounced in April 2024. The report does not mention
`proof_id`; it covers the separate Merkle-root flaw used in the real theft (see
`2026-06-AztecEscapeHatch_exp`). The root fix belongs in
[`escape_hatch_circuit.cpp`](https://github.com/adria0/aztec-2-bug-bounty/blob/master/barretenberg/src/aztec/rollup/proofs/escape_hatch/escape_hatch_circuit.cpp):
publish `proof_id` as a constrained constant 0 instead of `public_witness_ct(&composer, 0)`. That
would need a new verification key, which the deployed contract cannot take. The patch is ours: the
contract enforces the value the circuit was meant to fix, only for the proof shape that comes from
that circuit. Aztec later deleted the escape hatch circuit altogether (aztec-connect PR #402,
[commit 8c3953a](https://github.com/AztecProtocol/aztec-connect/commit/8c3953a4d79e3130508389ff4a55a5dfd2fb3c49)).
That would also stop this attack, but it removes the escape hatch path for every proof, so it is
broader than this bug needs. Remediation item 2 above ("settlement should not branch on
`proof_id`") is not what this patch does: the regular rollup circuits use non-zero proof ids for
account proofs, so the branch stays.

**Verified with Foundry.** The patched source
([patch/src/contracts/RollupProcessor.sol](patch/src/contracts/RollupProcessor.sol)) is compiled
with the on-chain compiler settings (solc 0.6.10, optimizer 200 runs), immutables carried over, and
etched over the live `RollupProcessor` at block 25,295,800
([patch/runtime/](patch/runtime/0x737901bea3eeb88459df9ef1be8ff3ae1b42a2ba.hex)).
[test/AztecEscapeHatch_exp2_patch.sol](test/AztecEscapeHatch_exp2_patch.sol) runs the same two
proofs against both versions:

```bash
_shared/run_poc.sh 2026-06-AztecEscapeHatch_exp2 -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_forgedNoteWithdrawsDai` (control, original code) | PASS: receiver +150,000 DAI, rollup −150,000 DAI, forged note inserted (`dataSize` 2), no deposit debited |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: proof 1 reverts with `ESCAPE_HATCH_PROOF_ID_NOT_ZERO`, proof 2 with `INCORRECT_DATA_START_INDEX`; rollup stays at 150,095.70 DAI, receiver +0, `dataRoot`, `dataSize` and `nextRollupId` unchanged |
| `test_patched_proofIdZeroEscapeWithdrawalStillSettles` (functionality) | PASS: a `proof_id = 0` escape-hatch withdrawal is verified and pays its 150,000 DAI public output; roots and `nextRollupId` are committed |
| `test_patched_proofIdZeroPassesGuardToVerifier` (functionality) | PASS: the forged proof relabelled `proof_id = 0` passes the guard and is rejected by the verifier (`proof verification failed`) |

The PoC's own tests (`testExploit`, `testBugIsOneField`) still pass on the original code.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the `require` in
`processRollupProof()` where the `proof_id = 1` proof is turned away.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-06-AztecEscapeHatch_exp2 -vvvvv
```

- RPC: mainnet archive (block 25,295,800). Result: `[PASS] 2 tests` — `proof_id=1` funded output
  honoured without settlement.

---

*Reference: Aztec escape-hatch unconstrained `proof_id` witness, mainnet, Jun 22 2026 (educational).*
