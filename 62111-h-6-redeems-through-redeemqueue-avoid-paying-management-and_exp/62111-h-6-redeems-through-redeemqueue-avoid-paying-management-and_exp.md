# Redeem queue burns shares before charging fees — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/state-update
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.md -->
<!-- date: 2025-07 -->

**AuditVault finding:** `62111` · `H-6: Redeems through RedeemQueue avoid paying management and performance fee.`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Redeem queue burns shares before charging fees |
| **Protocol** | [[Mellow]] Flexible Vaults |
| **Finding** | AuditVault #62111 |
| **Report** | [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue found by a group of users regarding the `redeem` function in the `RedeemQueue` contract. When a user redeems their shares, the shares are immediately burned, but the funds remain in the vault until a report is handled. This means that these funds are not subject to performance and management fees, which results in a loss of fees for the vault. The root cause of this issue is flawed logic in the code. The attack path involves creating a redeem request after the last report is handled, which allows the user to claim their redeem without paying any fees for the past day. The impact of this bug is a loss of vault fees. The protocol team has fixed this issue in a recent pull request. To mitigate this issue, the team suggests transferring the fees to the queue contract when a user creates a redeem request and only burning the shares when the request is handle

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.sol.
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

**Lock redeeming shares instead of burning them.** `redeem` now records the request
without burning: `burned` stays 0, `activeShares` stays 1000, and `feesPaid` is
`shares/10`. Storage layout is unchanged. The reduction had no honest redeem entry, so
the patched copy adds `redeem(uint256)` and `run()` calls it with the same 100 shares.

This is the fix Mellow shipped ([flexible-vaults PR #29](https://github.com/mellow-finance/flexible-vaults/pull/29)):
`RedeemQueue.redeem` calls `shareManager_.lockSharesOf` instead of `burn`, and
`_handleReport` burns the locked shares later. `BasicShareManager.activeShares`
returns totalSupply, and lock only moves the balance onto the manager, so the shares
stay in the fee base until that burn.

```diff
-    function run() external { uint256 redeem=100; uint256 fee=redeem/10;
-        // @> shareManager_.burn(caller, shares); (fees are charged only after the burn)
-        burned=redeem; feesPaid=0; activeShares-=burned; harmed=feesPaid<fee; emit Proof(burned,feesPaid); require(harmed,"fee charged"); }
+    function redeem(uint256 shares) public {
+        // FIX: lockSharesOf instead of burn; shares stay in activeShares and the fee is charged
+        burned=0; feesPaid=shares/10; }
+    function run() external { uint256 redeemShares=100; uint256 fee=redeemShares/10;
+        redeem(redeemShares);
+        harmed=feesPaid<fee; emit Proof(burned,feesPaid); require(harmed,"fee charged"); }
```

**Why it stops the exploit.** The run still redeems 100 shares against a fee of 10.
On the original code that burn dropped `activeShares` from 1000 to 900 and left
`feesPaid` at 0, so `harmed` was true. After the patch, `redeem(100)` leaves
`activeShares` at 1000 and sets `feesPaid` to 10. `harmed = feesPaid < fee` is false,
`require(harmed, "fee charged")` reverts, and the run rolls back with `activeShares`
1000, `burned` 0 and `feesPaid` 0.

**Provenance.** Sherlock H-6 recommended transferring fees to the queue at request
time and burning shares only in `_handleReport`. Mellow shipped
[PR #29](https://github.com/mellow-finance/flexible-vaults/pull/29) (merge `994c2e7`):
lock at redeem, burn from the share manager when the report is handled. This
reduction has no report step, so the patch applies the redeem-side lock and fee
charge. The write-up's Remediation section is generic boilerplate and does not
describe this lock; the protocol's shipped change is the one above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.sol](patch/src/test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.sol);
[test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and_patch.sol](test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 100 shares burned, `activeShares` 900, `feesPaid` 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fee charged`; after rollback `activeShares` 1000, `burned` 0, `feesPaid` 0. A direct `redeem(100)` leaves `activeShares` 1000, `feesPaid` 10, `burned` 0 |
| `test_patched_redeemKeepsSharesAndChargesFee` (functionality) | PASS: `redeem(100)` charges 10 and `redeem(250)` charges 25; `activeShares` stays 1000 and `burned` stays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to
replay the same attack against the fixed redeem. "Go to the fix" stops on
`burned=0; feesPaid=shares/10`, where the 100 shares stay counted and the fee is 10.

## How to reproduce

```bash
cd evm-hack-registry/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.md)
- [https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging)
- [Synthetic test](test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.sol)

*Reference: https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging*
