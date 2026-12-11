# Notional values an unfinalized withdrawal split at the whole withdrawal

> **Vulnerability classes:** vuln/logic/withdraw-valuation · vuln/defi/collateral-overvalue

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 40-share piece of a 100-share withdrawal is valued at 100, which is 60 too high |
| **Vulnerable contract** | `Vault.valueOf` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | An unfinalized split falls through to the full withdrawal value |

```mermaid
flowchart TD
    A["A withdrawal of 100 shares is worth 100 and this piece is 40"] --> B["The split exists and finalized is false"]
    B --> C["VULN valueOf returns the whole 100"]
    C --> D["The account is marked 60 above the 40 it holds"]
    B --> E["Control returns full times vaultShares over totalShares"]
    E --> F["The same piece is valued at 40"]
```

## TL;DR

`_calculateValueOfWithdrawRequest` is supposed to scale a split by `vaultShares / totalShares` once the split is finalized. The quoted branch returns the full withdrawal value when `finalized` is still false.

The withdrawal is worth 100. This piece is 40 shares of 100. `valueOf` stores 100. The control returns `100 * 40 / 100`, which is 40. The overstatement is 60.

## The vulnerable code

```solidity
if (w.hasSplit) {
    SplitWithdrawRequest memory s = splits[w.requestId];
    if (s.finalized) {
        return fullValue[w.requestId] * w.vaultShares / s.totalShares;
    }
}
borrowTokenValue = _getValueOfWithdrawRequest(w); // @> VULN: the unfinalized 40-share piece is valued as the whole 100
```

## Impact

Collateral and borrow checks that read this value treat a 40-share piece as the entire 100. The account is overvalued by 60.

## Fix

**Scale an unfinalized split to the account's share of the withdrawal.** `valueOf` gains an
`else` branch for a split that is not finalized: it reads the whole request's value and multiplies
it by `w.vaultShares / s.totalShares`. Requests that are not split, finalized splits and empty
requests take the same paths as before; the storage layout and the interface are unchanged. This is
the fix Notional shipped for the finding
([leveraged-vaults commit ebeb195](https://github.com/notional-finance/leveraged-vaults/commit/ebeb1957f8e2af2ee08215d99150272e6331c6d3), PR 90).

```diff
             if (s.finalized) {
                 return fullValue[w.requestId] * w.vaultShares / s.totalShares;
+            } else {
+                uint256 totalValue = _getValueOfWithdrawRequest(w);
+                // FIX: scale the total value of the withdraw request to the account's share of the request
+                borrowTokenValue = totalValue * w.vaultShares / s.totalShares;
+                lastValue = borrowTokenValue;
+                return borrowTokenValue;
             }
         }
-        borrowTokenValue = _getValueOfWithdrawRequest(w); // @> VULN: the unfinalized 40-share piece is valued as the whole 100
+        borrowTokenValue = _getValueOfWithdrawRequest(w); // not split: the whole request belongs to this account
         lastValue = borrowTokenValue;
```

**Why it stops the exploit.** The harm is an unfinalized 40-share piece of a 100-share withdrawal
worth 100 being valued at the whole 100. With the fix the piece takes the new branch and is valued
at `100 * 40 / 100 = 40`. The run's check that it got the whole withdrawal
(`require(quoted == FULL)`) reverts with `valued as the whole withdrawal`, the run is rolled back
and no OVER-VALUE is marked. Valuing the same seeded state on the patched vault returns and stores
40.

**Provenance.** Sherlock issue 78 is marked Sponsor Confirmed; the sponsor's fix is
[notional-finance/leveraged-vaults PR 90](https://github.com/notional-finance/leveraged-vaults/pull/90),
which the Lead Senior Watson signed off. Its commit ebeb195 adds the `else` branch
`totalValue * w.vaultShares / s.totalVaultShares` to `_calculateValueOfWithdrawRequest` and also
changes `_getValueOfWithdrawRequest` to take `(requestId, totalVaultShares, stakeAssetPrice)` so
each vault values the whole request. In this model `_getValueOfWithdrawRequest` already returns the
whole request's value, so only the `else` branch is adopted. The branch also writes `lastValue`,
the model's record of the stored value.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd.sol](patch/src/test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd.sol);
[test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd_patch.sol](test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unfinalized_split_is_valued_at_100` (control, original code) | PASS: stored value 100, 60 OVER-VALUE marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `valued as the whole withdrawal`; nothing marked; the same state is valued at 40 |
| `test_patched_splitPiecesSumToWhole` (functionality) | PASS: pieces of 40 and 60 shares value at 40 and 60 (sum 100); unsplit request 100; 30 of 90 shares of 45 is 15; finalized split 40; empty request 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the line that scales the piece to 40.

## How to reproduce

```bash
cd 35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd_exp
forge test -vv
```

`test_exploit_unfinalized_split_is_valued_at_100` asserts the stored value is 100. `test_control_scales_the_piece_to_40` asserts the scaled value is 40.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd.md
- Sherlock contest: leveraged-vaults, 2024-06
