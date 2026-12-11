# Prime Vaults — removed strategy remains callable during withdrawal

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64014-h-01-removed-strategy-can-bypass-removal-and-block-withdrawa.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | A strategy deleted from the registry still withdraws 100 units; a pair strategy would instead freeze the loop. |
| Vulnerable contract | `PrimeStrategy.withdraw` in [test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol](test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Removed registry entry defaults to active-kind path |

## TL;DR

`removeStrategy` deletes a struct, resetting `kind` to `SingleAsset` and `active` to false. `PrimeStrategy` ignores `active`, so its withdrawal queue still calls the removed strategy (or reverts for pair assets).

## Background

Strategy removal is an administrative safety control. Withdrawal priority must skip inactive entries and continue to the next live strategy.

## The vulnerable code

```solidity
(StrategyKind kind,) = registry.strategies(priority);
// @> VULN: active is ignored after delete resets kind to zero.
if (kind == StrategyKind.SingleAsset) {
    withdrawn = SingleAssetStrategy(priority).withdraw(shortfall);
}
```

## Root cause

The registry's deletion semantics and consumer's enum-only dispatch disagree. A deleted entry is interpreted as `SingleAsset` and remains reachable from the priority queue.

## Preconditions

- A strategy is present in withdrawal priority.
- The owner removes it with `delete`.
- The vault performs no `active` check before external withdrawal.

## Attack walkthrough

1. Register a single-asset strategy with 100 units and queue it.
2. Delete the registry entry.
3. Call `withdraw(100)`; the removed address is still called and returns 100. Trace assertion: [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart TD
    R[removeStrategy: delete entry] --> D[kind = SingleAsset, active = false]
    D --> Q[withdrawPriority still contains address]
    Q --> X[PrimeStrategy calls removed strategy]
    X --> H[Bypass or pair-asset withdrawal DoS]
```

## Remediation

Read and enforce `active`; return zero for inactive entries and continue the queue. Wrap untrusted strategy calls in `try/catch` so one removed/reverting strategy cannot freeze all withdrawals.

## Fix

**Skip removed (inactive) strategies in the withdrawal queue.** `PrimeStrategy.withdraw` now reads
the registry entry's `active` flag together with `kind` and returns 0 when the strategy is
inactive, before the `kind` dispatch. Removal (`delete strategies[strategy]`), the storage layout
and the interface are unchanged; the line numbers stay the same.

```diff
     function withdraw(uint256 shortfall) external returns (uint256 withdrawn) {
-        (StrategyKind kind,) = registry.strategies(priority);
-        // @> VULN: active is ignored; deleted PairAsset entries can also
-        // become SingleAsset and still reach the external withdrawal call.
+        (StrategyKind kind, bool active) = registry.strategies(priority);
+        // FIX: a removed (inactive) strategy is skipped: withdraw 0 and let the queue move on.
+        if (!active) return 0;
         if (kind == StrategyKind.SingleAsset) {
             withdrawn = SingleAssetStrategy(priority).withdraw(shortfall);
         }
```

**Why it stops the exploit.** After `removeStrategy` the deleted entry still reads as
`kind = SingleAsset (0)`, which is what let the vault call the removed strategy. It also reads as
`active = false`, and the vault now checks that first: `vault.withdraw(100)` returns 0 without
calling the removed strategy, which keeps its 100 units. The run's check that the removed strategy
paid out 100 (`require(withdrawnAfterRemoval == 100, ...)`) reverts with
`removed strategy was skipped` and the whole run is rolled back. The PoC models only the bypass
path; applied to the audited `PrimeStrategy` as recommended (in `_withdrawSingle()` and
`_withdrawPair()`), the same early return also closes the DoS path: a removed `PairAsset` strategy
returns 0 instead of reaching the `kind` check that reverts, so the withdrawal loop moves on.

**Provenance.** Shieldify's H-01 recommendation
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Prime-Vaults-Security-Review.md)):
read `(kind, active)` from the registry, return 0 for inactive strategies, and keep the `kind`
checks for active ones. The team marked the finding Fixed (fixes review commit `ec4fef8` of
`prime-vaults/prime-vaults-strategy`), but that repository is not public, so the shipped code
could not be checked. The PoC's `PrimeStrategy` folds `_withdrawSingle()` into `withdraw`, so the
check goes there. The optional `try/catch` around strategy calls in the recommendation is not
needed for this bug and is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol](patch/src/test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol);
[test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals_patch.sol](test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_removed_strategy_still_called_after_registry_delete` (control, original code) | PASS: the removed strategy is still called and pays out 100; entry reads `kind = 0`, `active = false` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `removed strategy was skipped`; the strategy keeps 100 units; repeating the steps, `withdraw(100)` returns 0 |
| `test_patched_activeStrategyStillWithdraws` (functionality) | PASS: an active strategy pays 40, then the remaining 60; a removed strategy is skipped and pays again once re-added |
| `test_patched_unregisteredStrategySkipped` (functionality) | PASS: a strategy that was never registered is not called |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on `vault.withdraw(100)`, which now returns
0 because the removed strategy is skipped.

## How to reproduce

```bash
cd evm-hack-registry/64014-h-01-removed-strategy-bypass-removal-block-withdrawals_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #64014](https://github.com/Auditware/AuditVault/blob/main/findings/64014-h-01-removed-strategy-can-bypass-removal-and-block-withdrawa.md)
- [Shieldify Prime Vaults review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Prime-Vaults-Security-Review.md)
- [Synthetic test](test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Prime-Vaults-Security-Review.md*
