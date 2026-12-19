# Zero-value transfer doubles staking rewards — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.md -->
<!-- date: 2025-01 -->

**AuditVault finding:** `44004` · `[C-01] Malicious Users Can Steal All Staking Rewards From `StakedCSX` Due to a Logical Error`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Zero-value transfer doubles staking rewards |
| **Protocol** | [[Csx]] |
| **Finding** | AuditVault #44004 |
| **Report** | [https://github.com/shieldify-security/audits-portfolio-md/blob/main/CSX-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/CSX-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The report details a critical bug in the `_claimToCredit()` function of the `StakedCSX.sol` contract. This function has a logical error where the addition assignment operator is used instead of the plain assignment operator. This results in the credit values being doubled on each call, which can be exploited to drain all the staking rewards from the contract. The bug has been identified in the `StakedCSX.sol` file and the team has recommended replacing the addition assignment operators with plain assignment operators to fix the vulnerability. The team has since removed the `credit` mapping and made modifications to the `_updateRewardRate()` function to address the issue.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.sol.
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

**Assign the current reward to credit instead of adding it again.** `transfer` now stores
`credit = pending` in place of `credit += pending`. Storage layout and the `transfer` / `run`
interface are unchanged. This is the assignment CSX shipped when it rewrote `StakedCSX`
([commit 3fe0800](https://github.com/csx-protocol/csx-contracts/commit/3fe08003ac46d6e3256693209e04a9e58f8ead3e)):
`_updateReward` stores `rewards[account][token] = earned(account, token)`, and `earned` already
includes the stored rewards.

```diff
     function transfer(address,uint256) external { // @> reward crediting runs again even for a zero-value token transfer
-        credit+=pending; }
+        credit=pending; } // FIX: assign the current reward; do not add it again
```

**Why it stops the exploit.** The run makes four zero-value `transfer` calls. On the original
code each call does `credit += pending`, so credit goes 500, 1000, 1500, 2000 and
`require(harmed, "reward stable")` passes because `credit > pending`. With the assignment,
each call writes 500, credit stays 500, `harmed` is false, and `run()` reverts with
`reward stable`. The revert rolls the state back: `credit` is 0 and `harmed` is false.
Replaying the same four transfers on a fresh patched instance leaves `credit` at 500.

**Provenance.** Shieldify C-01 recommended replacing `+=` with `=` in `_claimToCredit`,
because `rewardOf()` already adds the stored `credit`. The team response in the report is
that CSX removed the `credit` mapping and changed the reward update. That rewrite is
commit 3fe0800 on `shieldify-audit-fixes`: `_claimToCredit` is gone, and `_updateReward`
assigns `rewards = earned(...)`. The public `main` branch still has the original `+=`.
The PoC models the add-again as `credit += pending`; the patch uses the shipped assignment.
The TL;DR on this page says the team recommended the `+=` to `=` change; that recommendation
is the auditors', and the shipped code is the rewrite above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.sol](patch/src/test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.sol);
[test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak_patch.sol](test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: four transfers book credit 500, 1000, 1500, 2000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reward stable`; after the same four transfers credit is 500 |
| `test_patched_transferCreditsPendingOnce` (functionality) | PASS: the first transfer books 500; later transfers, including a non-zero amount, leave credit at 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed crediting. "Go to the fix" stops on the second transfer, which now
assigns 500 instead of adding it.

## How to reproduce

```bash
cd evm-hack-registry/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.md)
- [https://github.com/shieldify-security/audits-portfolio-md/blob/main/CSX-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/CSX-Security-Review.md)
- [Synthetic test](test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/CSX-Security-Review.md*
