# Karak NativeVault: `activeValidatorCount` is never incremented, bricking every snapshot

> **Vulnerability classes:** vuln/dos · vuln/arithmetic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `validateWithdrawalCredentials` registration tail and the snapshot machinery (`_startSnapshot` / `validateSnapshotProofs` / `_updateSnapshot`) are reproduced **verbatim** (missing increment marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Karak-security-review-June.md -->

## Root cause

In `NativeVaultLib.validateWithdrawalCredentials`, a validator is registered as `ACTIVE` with its `restakedBalanceWei` set and written back to storage — but `ownerToNode[nodeOwner].activeValidatorCount` is never set or increased. The counter is only ever *decremented* (in `validateSnapshotProof` when a validator's beacon balance hits 0), so it starts and stays at 0. The verbatim registration tail, with the missing increment marked:

```solidity
        validatorDetails.status = NativeVaultLib.ValidatorStatus.ACTIVE;
        validatorDetails.validatorIndex = validatorFieldsProof.validatorProof.validatorIndex;
        validatorDetails.lastBalanceUpdateTimestamp = updateTimestamp;
        validatorDetails.restakedBalanceWei = restakedBalanceWei;
@>      self.ownerToNode[nodeOwner].validatorPubkeyHashToDetails[validatorPubkeyHash] = validatorDetails;
        // missing: self.ownerToNode[nodeOwner].activeValidatorCount++;
```

Because `activeValidatorCount` stays 0, `_startSnapshot` seeds `remainingProofs = node.activeValidatorCount = 0`, and the verbatim `snapshot.remainingProofs--;` in `validateSnapshotProofs` underflows on the very first submitted proof (Solidity 0.8 checked arithmetic → `Panic(0x11)` revert).

## Why it's exploitable here

A node that has registered a real validator can therefore never complete a balance snapshot:

1. A node owner registers one validator with 32 ETH restaked through `validateWithdrawalCredentials`. The bug leaves `activeValidatorCount == 0` even though a live validator now backs the node's consensus balance.
2. `startSnapshot` builds a `Snapshot` with `remainingProofs = 0`, then sets `currentSnapshotTimestamp` — the node is now mid-snapshot.
3. The owner submits the validator's balance proof via `validateSnapshotProofs`. The loop runs `snapshot.remainingProofs--` on `0`, underflowing → `Panic(0x11)` revert.
4. Every subsequent attempt reverts identically, and the node is stuck with `currentSnapshotTimestamp` set. The 32 ETH of restaked balance can never be finalized or credited — the node's restaked-ETH accounting is permanently bricked (DoS). A control node using the one-line-fixed path (`activeValidatorCount == 1 → remainingProofs == 1`) completes its snapshot, proving the revert is caused precisely by the missing increment.

## Attack path

```mermaid
flowchart TD
  S0["Read the empty validator record"]
  S1["Counter never incremented on registration"]
  S2["Load validator for the balance proof"]
  S3["Entry point registers withdrawal credentials"]
  S4["Snapshot created with zero proofs"]
  H["First real proof underflows remainingProofs — snapshot bricked, 32 ETH frozen"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L94** — Read the empty validator record: Setup: validateWithdrawalCredentials loads the node's blank ValidatorDetails into memory before marking the validator ACTIVE.
2. **L101** — Counter never incremented on registration: Root cause: the active validator is written back to storage but `activeValidatorCount++` is missing, so the node's counter stays at 0.
3. **L136** — Load validator for the balance proof: During a snapshot, validateSnapshotProof reads the validator's details to compute its beacon-balance delta against the restaked amount.
4. **L191** — Entry point registers withdrawal credentials: Setup: the public validateWithdrawalCredentials takes the validator pubkey hash and restaked balance, delegating to the buggy library function.
5. **L234** — Snapshot created with zero proofs: startSnapshot emits SnapshotCreated after seeding remainingProofs from activeValidatorCount — which the bug left at 0 despite a live validator.
6. **L260** — Finalize the snapshot: _updateSnapshot runs after the proof loop to decide whether the snapshot is complete and the node's restaked ETH should be credited.
7. **L275** — Credit branch fires on zero remaining: Because remainingProofs is 0, _updateSnapshot takes the credit branch and emits SnapshotFinished, letting creditedNodeETH update without any valid proof.
8. **L304** — Record the frozen restaked ETH: The harness mints the victim's 32 ETH of unfinalizable restaked balance to the SINK marker, quantifying the funds permanently frozen by the DoS.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: a node registers a 32 ETH validator, `activeValidatorCount` stays 0, `startSnapshot` seeds `remainingProofs = 0`, and the first `validateSnapshotProofs` reverts with an arithmetic underflow (`Panic 0x11`) — the node can never finalize its snapshot, permanently freezing the restaked ETH. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Increment activeValidatorCount when a validator's withdrawal credentials are verified.**
`NativeVaultLib.validateWithdrawalCredentials` gains one line, `activeValidatorCount++`, right
after it writes the ACTIVE validator to storage. The PoC's `@> VULN` comment on the line above is
dropped. Nothing else changes: the storage layout, the interface and the snapshot code are as
before. This is the fix Karak shipped: the code Karak submitted to the Code4rena July 2024 audit
has the same line in the same place
([NativeVaultLib.sol L177-L182](https://github.com/code-423n4/2024-07-karak/blob/d19a4de35bcaf31ccec8bccd36e2d26594d05aad/src/entities/NativeVaultLib.sol#L177-L182)).

```diff
         validatorDetails.validatorIndex = validatorFieldsProof.validatorProof.validatorIndex;
         validatorDetails.lastBalanceUpdateTimestamp = updateTimestamp;
         validatorDetails.restakedBalanceWei = restakedBalanceWei;
-        self.ownerToNode[nodeOwner].validatorPubkeyHashToDetails[validatorPubkeyHash] = validatorDetails; // @> VULN: activeValidatorCount is never set/incremented here — missing `self.ownerToNode[nodeOwner].activeValidatorCount++;`
+        self.ownerToNode[nodeOwner].validatorPubkeyHashToDetails[validatorPubkeyHash] = validatorDetails;
+        self.ownerToNode[nodeOwner].activeValidatorCount++; // FIX: count the newly ACTIVE validator
     }
```

**Why it stops the exploit.** The harm comes from `startSnapshot` seeding `remainingProofs` with a
count of 0 while the node has a live 32 ETH validator, so the first `remainingProofs--` underflows.
With the fix the victim's count is 1, the snapshot expects one proof, the proof takes
`remainingProofs` from 1 to 0, and `_updateSnapshot` finishes the snapshot and credits the node's
32 ETH. The run's check that the count stayed 0 reverts with
`precondition: activeValidatorCount must stay 0`, so the whole run is rolled back and no frozen
ETH is marked at the sink. Repeating the victim's sequence on the patched vault ends with
`creditedNodeETH = 32e18` and no snapshot in progress. Counting validators also closes the
report's second impact: an empty `validateSnapshotProofs` batch no longer finalizes a snapshot
(and credits `creditedNodeETH` again) while proofs are still owed.

**Provenance.** Pashov Audit Group's recommendation for H-03 is this exact line; the report
records no per-finding fix status. The Code4rena July 2024 audit code
([code-423n4/2024-07-karak](https://github.com/code-423n4/2024-07-karak)) contains it at
`NativeVaultLib.sol` L182, so the patch is Karak's shipped fix. The `validateWithdrawalCredentialsFixed`
control twin in the PoC file is left as it was.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a.sol](patch/src/test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a.sol);
[test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a_patch.sol](test/38491-h-03-activevalidatorcount-is-never-set-or-increased-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missingActiveValidatorCount_bricksSnapshot` (control, original code) | PASS: victim count 0, snapshot proof reverts with `Panic(0x11)`, 32e18 frozen and marked at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `precondition: activeValidatorCount must stay 0`; 0 marked at the sink; the victim's sequence then gives count 1, snapshot finished, `creditedNodeETH = 32e18` |
| `test_patched_snapshotCountsEveryValidator` (functionality) | PASS: two validators give count 2; an empty proof batch credits nothing; the snapshot finishes only after both proofs; an exited validator (balance 0) drops the count to 1 and the next snapshot finishes with one proof |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the new `activeValidatorCount++` line,
executed when the victim's validator is registered.
