# Burve — Reserve share overflows due to strict reward calculation

> **Vulnerability classes:** integer-bounds · underflow · reward-calculation · fix-arithmetic

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — reserve share counter overflows → trim/deposit DoS |
| **Protocol** | Burve ReserveLib |
| **Vulnerable code** | `shares = (amount * reserve.shares[idx]) / balance` with no floors |
| **Bug class** | Share inflation / overflow from dust deposits |
| **Finding** | Sherlock 2025-04-burve · #56958 · H-9 · TessKimy |
| **Report** | [sherlock-audit/2025-04-burve-judging](https://github.com/sherlock-audit/2025-04-burve-judging) |
| **Fix** | [itos-finance/Burve#78](https://github.com/itos-finance/Burve/pull/78) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `ReserveLib.deposit` mints shares as `amount * shares / balance`.
2. Dust residuals leave `balance` tiny while `amount > 0` still mints.
3. Repeated inflation drives `shares` near `type(uint256).max`.
4. Next deposit panics on `shares += minted` → permanent DoS of trim paths.

---

## The vulnerable code

```solidity
shares = (balance == 0)
    ? amount * SHARE_RESOLUTION
    : (amount * reserve.shares[idx]) / balance; // @> VULN
reserve.shares[idx] += shares;
```

**Fix:** minimum balance/amount before minting reserve shares.

## Diagrams

```mermaid
flowchart TD
    A["trimBalance residual dust"] --> B["deposit amount against tiny balance"]
    B --> C["shares inflates"]
    C --> D{"shares near max?"}
    D -->|yes| E["shares += minted panics"]
    E --> F["trim and deposit DoS"]
```

## Impact

Total share overflow corrupts reserve accounting; functions that deposit to reserve revert forever.

## Sources

- [AuditVault finding #56958](https://github.com/Auditware/AuditVault/blob/main/findings/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula.md)
- [Sherlock issue #452](https://github.com/sherlock-audit/2025-04-burve-judging/issues/452)
- Source: `sherlock-audit/2025-04-burve@44cba36` Reserve.sol

## Fix

**Refuse reserve share mints when the amount or vault balance is below MIN_TRIM.** `DustReserve.deposit` now requires `amount >= MIN_TRIM` and `balance >= MIN_TRIM` before minting proportional shares. `MIN_TRIM` is 100, the floor Burve shipped. The empty-reserve seed mint, storage layout, and external interface stay the same. This is the fix Burve shipped ([PR 78](https://github.com/itos-finance/Burve/pull/78)).

```diff
     uint8 public constant SHARE_RESOLUTION = 100;
+    uint256 public constant MIN_TRIM = 100; // FIX: Burve VertexImpl.MIN_TRIM
     Vault public vault;
...
         } else {
-            // @> VULN: tiny balance + nonzero amount inflates shares without bound
-            minted = (amount * shares) / balance; // @> VULN
-            // FIX: require(amount >= minDeposit && balance >= minBalance);
+            // FIX: refuse dust amounts and dust balances that inflate reserve shares
+            require(amount >= MIN_TRIM && balance >= MIN_TRIM, "MIN_TRIM");
+            minted = (amount * shares) / balance;
         }
```

**Why it stops the exploit.** The run seeds the reserve with `deposit(1)`, which still mints 100 shares because the vault balance is 0. It then pins the observed vault balance at 1 and deposits `(type(uint256).max / 2) / 100`. On the original code that mint is `amount * 100 / 1`, shares become `2^255 + 100`, and the next deposit panics on `shares += minted`. With the fix, `balance` is 1, which is below `MIN_TRIM`, so the inflate deposit reverts with `MIN_TRIM`. `run()` reverts, shares stay uninflated, and the overflow DoS never starts. A later honest deposit of 1000 still mints 100000 shares, and a follow-up deposit of 500 mints 50000 more.

**Provenance.** Sherlock issue 452 lists the protocol fix as [itos-finance/Burve PR 78](https://github.com/itos-finance/Burve/pull/78). That PR adds `MIN_TRIM` in `VertexImpl.trimBalance` (10, then 100 in [commit 4401d87](https://github.com/itos-finance/Burve/commit/4401d87c97ee14feff9466da38f57e960443af8f)) and skips the trim when `residualReal < MIN_TRIM`, which is the finding's recommended minimum balance difference before trim. This PoC has no `trimBalance`; `DustReserve.deposit` is the minting path, and the mock vault leaves the observed balance sticky after the first deposit, so an amount floor alone would still mint against balance 1. The patch keeps `MIN_TRIM = 100` and applies it as a floor on both the deposit amount and the pre-deposit vault balance on the proportional path. Burve skipped the trim; this model reverts the dust deposit because `deposit` is called directly.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula.sol](patch/src/test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula.sol); [test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula_patch.sol](test/56958-h-9-reserve-share-overflows-due-to-too-strict-reward-calcula_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: shares inflate past `1e40` and the next deposit panics, leaving the overflow DoS in place |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `MIN_TRIM`; shares, vault tokens, and the DoS flag stay unset |
| `test_patched_depositMintsProportionalShares` (functionality) | PASS: deposit 1000 mints 100000 shares; deposit 500 mints 50000 more; deposit 1 reverts with `MIN_TRIM` and shares stay 150000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed reserve. "Go to the fix" stops on the `MIN_TRIM` check that rejects the inflate deposit against vault balance 1.
