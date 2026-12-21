# Panoptic Hypovault — poolExposure1 premium operands reversed

> **Vulnerability classes:** vuln/logic/wrong-math · impact/loss-of-funds/direct-drain · stale-price

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a_exp.sol](test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.md -->
<!-- date: 2025-06 -->

**AuditVault taxonomy:** `severity/high` · `sector/perpetuals` · `sector/oracle` · `platform/code4rena` · `defi/price-manipulation`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — wrong NAV → excess deposit shares → extract 100e18 from LPs |
| **Protocol** | Panoptic Hypovault / PanopticVaultAccountant |
| **Vulnerable code** | `poolExposure1 = long.left - short.left` (reversed) |
| **Bug class** | Sign / operand swap in premium accounting |
| **Finding** | Code4rena 2025-06-panoptic-hypovault · #62092 · **H-01** · 0xAura |
| **Report** | [code4rena 2025-06-panoptic-hypovault](https://code4rena.com/reports/2025-06-panoptic-hypovault) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Short premium is an asset; long premium is a liability.
2. `poolExposure0` correctly does short − long; `poolExposure1` reverses operands.
3. NAV understated (1050 vs 1250); deposit mints excess shares; redeem profits 100e18.

---

## The vulnerable code

```solidity
poolExposure0 = int256(uint256(shortPremium.rightSlot())) - int256(uint256(longPremium.rightSlot()));
poolExposure1 = int256(uint256(longPremium.leftSlot()))
    - int256(uint256(shortPremium.leftSlot())); // @> VULN
// FIX: short.left - long.left
```

---

## Root cause

`getAccumulatedFeesAndPositionsData` returns short (owed to vault) and long (owed by vault). Token1 exposure subtracts short from long instead of the reverse, flipping the premium contribution for token1.

## Attack walkthrough

1. Premiums: short (200,150), long (50,50) → correct net +250; buggy net +50.
2. Vault cash 1000 → buggy NAV 1050 vs correct 1250.
3. Deposit 1050 against 1050 NAV → 1000 shares (fair ~840).
4. Redeem against true value → +100e18 profit.

## Diagrams

```mermaid
flowchart TD
    A["shortPremium / longPremium"] --> B["poolExposure0 = short - long OK"]
    A --> C["poolExposure1 = long - short WRONG"]
    B --> D["NAV understated"]
    C --> D
    D --> E["deposit mints excess shares"]
    E --> F["redeem extracts LP value"]
```

## Impact

All deposits/withdrawals priced off `computeNAV` mis-value token1 premium exposure. Users can systematically over-mint shares or under-receive assets.

## Sources

- [AuditVault finding #62092](https://github.com/Auditware/AuditVault/blob/main/findings/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.md)
- [Code4rena 2025-06-panoptic-hypovault](https://code4rena.com/reports/2025-06-panoptic-hypovault)
- Reduced source: `PanopticVaultAccountant.sol` @ `code-423n4/2025-06-panoptic@8ef6d86`

## Fix

**Compute token1 premium exposure as short minus long.** `computeNAV` now sets
`poolExposure1` to `shortPremium.leftSlot() - longPremium.leftSlot()`, the same
order `poolExposure0` already uses on the right slot. Storage layout and the
external interface are unchanged. This is the fix Panoptic shipped
([hypovault commit f034e6f](https://github.com/panoptic-labs/hypovault/commit/f034e6f7ea14d8fd24f8547328bd2aaf7ad053bb)).

```diff
-            // token1 premium operands reversed (long - short instead of short - long)
-            poolExposure1 = int256(uint256(longPremium.leftSlot()))
-                - int256(uint256(shortPremium.leftSlot())); // @> VULN: reversed short/long for token1
-            // FIX: int256(uint256(shortPremium.leftSlot())) - int256(uint256(longPremium.leftSlot()));
+            // token1 premium: short is an asset, long is a liability (same as poolExposure0)
+            poolExposure1 = int256(uint256(shortPremium.leftSlot()))
+                - int256(uint256(longPremium.leftSlot())); // FIX: short - long for token1
+            // was: long.left - short.left
```

**Why it stops the exploit.** The run configures short left 150e18 and long left
50e18, seeds 1000e18 cash, then reads NAV. With the operands swapped, token1
contributes +100e18 instead of −100e18, so `computeNAV` returns 1250e18. The
run's `require(buggyNav == 1050e18, "buggy nav")` reverts, the later 1050e18
deposit and redeem never execute, and the 100e18 extraction does not happen.

**Provenance.** Code4rena H-01 recommended calculating `poolExposure1` the same
way as `poolExposure0`. Panoptic applied that swap in
[f034e6f7ea](https://github.com/panoptic-labs/hypovault/commit/f034e6f7ea14d8fd24f8547328bd2aaf7ad053bb)
("fix: inverted premium sign…", merged as PR #2). The patch applies only that
premium-sign change to this PoC's reduced `computeNAV`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.sol](patch/src/test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.sol);
[test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a_patch.sol](test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: buggy NAV 1050e18, correct NAV 1250e18, attacker profit 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy nav`; vault cash 0 after rollback, profit 0; `computeNAV` returns 1250e18 |
| `test_patched_depositRedeemAtFairNav` (functionality) | PASS: deposit 1250e18 mints 1000e18 fair shares; redeem returns 1250e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed accountant. "Go to the fix" stops on the `poolExposure1` line that
now subtracts long premium from short premium.
