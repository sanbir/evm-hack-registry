# EigenLayer — Beacon chain withdrawals at lastWithdrawalTimestamp are lost

> **Vulnerability classes:** frozen-funds · locked-funds · timestamp-dependence

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/40684-…sol](test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.md -->
<!-- date: 2024-03 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/restaking` · `sector/staking` · genome: `frozen-funds` · `locked-funds` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 32 ETH beacon withdrawal permanently stuck when restaking is activated in the same block |
| **Protocol** | EigenLayer — `EigenPod.proofIsForValidTimestamp` / `activateRestaking` |
| **Vulnerable code** | `timestamp > mostRecentWithdrawalTimestamp` (should be `>=`) |
| **Bug class** | Off-by-one timestamp guard / EIP-4895 ordering |
| **Finding** | Cantina — EigenLayer, Mar 2024 · #40684 · reporter **hash** |
| **Report** | [cantina_competition_eigenlayer_mar2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_eigenlayer_mar2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.md) |
| **Fix** | Use `>= mostRecentWithdrawalTimestamp` |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `activateRestaking` sets `mostRecentWithdrawalTimestamp = block.timestamp` and sweeps pod ETH.
2. Beacon-chain withdrawals for that timestamp execute **after** user txs (EIP-4895).
3. `verifyAndProcessWithdrawals` requires `timestamp > mostRecentWithdrawalTimestamp`.
4. A proof for the same timestamp is rejected — the ETH can never be claimed.

## Diagrams

```mermaid
sequenceDiagram
  participant User
  participant Pod as EigenPod
  participant Beacon as Beacon chain EIP-4895
  User->>Pod: activateRestaking at T
  Note over Pod: mostRecentWithdrawalTimestamp = T, balance swept
  Beacon->>Pod: credit 32 ETH withdrawal at T after user txs
  User->>Pod: verifyAndProcessWithdrawals proof ts=T
  Pod-->>User: revert timestamp not greater than mostRecent
  Note over Pod: 32 ETH stuck forever
```

## Impact

Beacon withdrawals that share a block/timestamp with `activateRestaking` (or any `_processWithdrawalBeforeRestaking`) are unrecoverable under the strict `>` guard.

## Fix

**Accept withdrawal proofs at mostRecentWithdrawalTimestamp itself.** The guard in
`proofIsForValidTimestamp` becomes non-strict (`>=`) and its revert message says "at or after".
That is the only code change: the storage layout, the interface and the rest of the pod are as
before (two doc comments that described the strict check are updated with it). This is the fix
EigenLayer shipped in [PR #479](https://github.com/Layr-Labs/eigenlayer-contracts/pull/479)
("fix: off-by-one error"), released in `v0.2.3-mainnet-m2`.

```diff
-    /// @notice Checks that `timestamp` is greater than mostRecentWithdrawalTimestamp
-    ///         (VULNERABLE form from the audit — fixed code uses `>=`).
+    /// @notice Checks that `timestamp` is greater than or equal to mostRecentWithdrawalTimestamp
+    ///         (fixed form, EigenLayer PR #479).
     modifier proofIsForValidTimestamp(uint64 timestamp) {
         require(
             // FIX: use `>=` so same-timestamp beacon withdrawals remain claimable
-            timestamp > mostRecentWithdrawalTimestamp, // @> VULN: strict `>` drops same-timestamp beacon withdrawals
-            "EigenPod.proofIsForValidTimestamp: beacon chain proof must be for timestamp after mostRecentWithdrawalTimestamp"
+            timestamp >= mostRecentWithdrawalTimestamp, // FIX: a proof for mostRecentWithdrawalTimestamp itself is accepted
+            "EigenPod.proofIsForValidTimestamp: beacon chain proof must be at or after mostRecentWithdrawalTimestamp"
         );
         _;
     }
```

**Why it stops the exploit.** `activateRestaking` stamps `mostRecentWithdrawalTimestamp = T` and
sweeps the pod, and the 32 ETH beacon withdrawal for `T` is credited after that sweep (EIP-4895
runs withdrawals after the block's transactions). Under `>` the proof for `T` was rejected forever.
With `>=` it passes the guard, `verifyAndProcessWithdrawals` marks `T` processed and routes the
32 ETH to the delayed withdrawal router for the pod owner; the pod is left with 0. The run's own
check that the proof fails (`require(!ok, ...)`) then reverts with
`same-ts proof should fail under vulnerable guard`, so no stkETH is marked as stuck. Withdrawals
before `T`, which the sweep already paid out, are still rejected.

**Provenance.** EigenLayer's fix, commit
[0d1c61a](https://github.com/Layr-Labs/eigenlayer-contracts/commit/0d1c61a80342dd5506d7de92e4094d68e19fd165)
in PR #479, applied verbatim to the PoC's reduced `EigenPod`; it is also the Cantina
recommendation. The PR added a regression test that proves a withdrawal at
`mostRecentWithdrawalTimestamp` and one that rejects a proof one second earlier; the functionality
test below checks the same two cases on the reduced pod.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.sol](patch/src/test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.sol);
[test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta_patch.sol](test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: proof for `T` rejected, 32 ETH stays in the pod, 32 stkETH marked as stuck |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `same-ts proof should fail under vulnerable guard`; 0 stkETH marked; replaying the steps, the proof for `T` is accepted and 32 ETH reaches the pod owner's delayed withdrawals, pod balance 0 |
| `test_patched_timestampGuardStillRejectsEarlierProofs` (functionality) | PASS: 1 ETH credited before activation is swept; its proof is rejected with the new message; the withdrawal at the stamp is paid once (`already processed` on retry); a later one is paid as before |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pod. "Go to the fix" stops on the `>=` guard that now accepts the proof
for the activation timestamp.

## Sources

- [AuditVault #40684](https://github.com/Auditware/AuditVault/blob/main/findings/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.md)
- [Cantina EigenLayer Mar 2024](https://cdn.cantina.xyz/reports/cantina_competition_eigenlayer_mar2024.pdf)
- Reduced from `EigenPod.sol` (`proofIsForValidTimestamp`, `_processWithdrawalBeforeRestaking`) as quoted in the finding; fixed form appears in Layr-Labs/eigenlayer-contracts@v0.2.3-mainnet-m2 with `>=`
