# Subsequent cross-chain borrow skips accrued interest — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/state-update · vuln/arithmetic/precision-loss
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.md -->
<!-- date: 2025-05 -->

**AuditVault finding:** `58397` · `H-28: Subsequent Cross‐Chain Borrows don’t Accrue interest on existing principal when borrowing the same Asset`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Subsequent cross-chain borrow skips accrued interest |
| **Protocol** | LEND |
| **Finding** | AuditVault #58397 |
| **Report** | [https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue that was found by a group of individuals on a platform called GitHub. The issue involves borrowing the same asset more than once on a specific chain, which causes the recorded debt to be less than the actual debt. This can result in incorrect calculations of account liquidity, allowing the user to borrow more than they should be allowed to. The root cause of this issue is due to a mistake in the code that updates the user's borrowed amount. This bug can be exploited by a user who initiates multiple cross-chain borrows on the same asset with enough time in between. The impact of this bug is that it can potentially lead to an illiquid market. A proof of concept can be provided upon request. To mitigate this issue, the code needs to be modified to account for the accumulated borrow index when updating the existing borrowed amount.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Accrue interest on the existing principal before adding a new cross-chain borrow.** When a
second cross-chain borrow of the same asset updates the existing record, its principal is first
scaled by the borrow index accrued since it was recorded (`principle * newIndex / oldIndex`), and
only then is the new amount added. In the PoC's model that is one expression on the marked line
(plus the comment above it, which now shows the fixed `CrossChainRouter` statement); the storage
layout and the interface are unchanged.

```diff
     function run() external { uint256 oldPrincipal=100; uint256 oldIndex=1e18; uint256 currentIndex=2e18; uint256 nextBorrow=10;
-        // @> userBorrows[index].principle = userBorrows[index].principle + payload.amount;
-        recorded=oldPrincipal+nextBorrow; actual=(oldPrincipal*currentIndex/oldIndex)+nextBorrow; harmed=recorded<actual; emit Proof(recorded,actual); require(harmed,"interest not lost"); }
+        // FIX: userBorrows[index].principle = (userBorrows[index].principle * payload.borrowIndex) / userBorrows[index].borrowIndex + payload.amount;
+        recorded=(oldPrincipal*currentIndex/oldIndex)+nextBorrow; actual=(oldPrincipal*currentIndex/oldIndex)+nextBorrow; harmed=recorded<actual; emit Proof(recorded,actual); require(harmed,"interest not lost"); }
```

**Why it stops the exploit.** The model has an existing cross-chain borrow of 100 recorded at
index 1e18, the borrow index now at 2e18, and a new borrow of 10. The vulnerable update recorded
100 + 10 = 110 while the real debt is 100 * 2 + 10 = 210, so 100 of accrued interest vanished from
the source chain's view of the user's debt. With the fix the record is 210, equal to the real
debt; `harmed` is false, the run's `require(harmed)` reverts with `interest not lost` and the run
is rolled back (`recorded`, `actual` 0, `harmed` false).

**Provenance.** The Sherlock finding
([issue #1011](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/1011))
recommends scaling the existing `principle` by the accrued borrow index before adding
`payload.amount`, the way `_handleBorrowCrossChainRequest` on the destination chain already updates
its collateral record. The sponsor confirmed it and Sherlock lists fix commit
`tenfinance/Lend-V2@8df0853`, but that repository is not public, so the shipped code could not be
read; the patch follows the recommendation. The recommendation's sample divides by
`currentBorrowIndex`, a variable that does not exist in `_handleValidBorrowRequest` on the source
chain; the index the destination chain sends back is `payload.borrowIndex` (already written to the
record on the next line), so the fixed statement uses that.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.sol](patch/src/test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.sol);
[test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e_patch.sol](test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e_patch.sol)
runs the same `Exploit` against it. The model has no honest entry point (`run()` always uses the
same numbers), so the functionality test checks the fixed update in a small borrow-record harness.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: recorded debt 110, real debt 210 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `interest not lost`; nothing recorded; the same numbers through the fixed update give 210 |
| `test_patched_subsequentBorrowKeepsAccruedDebt` (functionality) | PASS: with no interest the update is the plain sum (100e18 + 10e18 = 110e18); 1000e18 at 1.00 then 500e18 at 1.05 gives 1550e18, then 100e18 at 1.155 gives 1805e18, and the single record is worth exactly the three borrows accrued separately |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the line where the old principal is
brought to the current index before the new borrow is added.

## How to reproduce

```bash
cd evm-hack-registry/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.md)
- [https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging)
- [Synthetic test](test/58397-h-28-subsequent-crosschain-borrows-dont-accrue-interest-on-e.sol)

*Reference: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging*
