# Strata Tranches — sUSDe withdrawers always incur a loss (inverted CDO params)

> **Vulnerability classes:** wrong-order · indirect-loss · parameter-swap

> **Reproduction:** self-contained Foundry PoC, forge-std only, no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/oracle` · `sector/staking` · `platform/cyfrin` · `wrong-order` · `indirect-loss`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — withdrawer burns full Tranche shares but receives ~66% of requested sUSDe |
| **Protocol** | Strata Tranches v2.0 |
| **Vulnerable code** | `Tranche::_withdraw` → `cdo.withdraw(..., baseAssets, tokenAssets)` inverted |
| **Bug class** | Swapped call arguments |
| **Finding** | Cyfrin · Strata 2025-10-08 · #63222 |
| **Report** | [Cyfrin Strata](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-08-cyfrin-strata-tranches-v2.0.md) |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Withdraw of 100 sUSDe (worth 150 USDe at 1.5 rate) burns 150 JRT shares.
2. Tranche passes `(baseAssets, tokenAssets)` but CDO expects `(tokenAmount, baseAssets)`.
3. Strategy runs `previewWithdraw(tokenAssets)` instead of `previewWithdraw(baseAssets)` → ~66.67 sUSDe out.
4. User permanently loses USDe value relative to burned shares.

## The vulnerable code

```solidity
cdo.withdraw(address(this), token, baseAssets, tokenAssets, receiver); // @> VULN inverted
// FIX: cdo.withdraw(address(this), token, tokenAssets, baseAssets, receiver);
```

## Root cause

Argument order mismatch between Tranche and CDO/Strategy withdraw APIs.

## Preconditions

- sUSDe/USDe exchange rate ≠ 1 (after yield).
- User withdraws sUSDe (not plain USDe).

## Attack walkthrough

1. Bootstrap sUSDe rate to 1.5 via yield donation.
2. Deposit 100 sUSDe → 150 JRT.
3. Withdraw 100 sUSDe → all shares burned, ~66.67 sUSDe returned.

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Tranche
    participant CDO
    participant Strategy
    User->>Tranche: withdraw 100 sUSDe
    Tranche->>Tranche: burn 150 JRT
    Tranche->>CDO: withdraw baseAssets then tokenAssets
    Note over CDO: args inverted
    CDO->>Strategy: previewWithdraw wrong base
    Strategy-->>User: ~66.67 sUSDe
```

## Impact

Every sUSDe withdrawal under-pays the user while burning full share entitlement.

## Fix

**Pass tokenAssets and baseAssets to cdo.withdraw in the order the CDO expects.** `Tranche._withdraw`
now passes `tokenAssets` as the CDO's `tokenAmount` and `baseAssets` as its `baseAssets`. Only that
call (and its two comment lines) changes: the share burn, the storage layout and every interface
stay as they were.

```diff
         totalSupply -= shares;
         balanceOf[owner] -= shares;
 
-        // Sends baseAssets first and then tokenAssets — inverted vs CDO signature
-        cdo.withdraw(address(this), token, baseAssets, tokenAssets, receiver); // @> VULN: inverted (baseAssets, tokenAssets); CDO expects (tokenAmount, baseAssets)
-        // FIX: cdo.withdraw(address(this), token, tokenAssets, baseAssets, receiver);
+        // Sends tokenAssets first and then baseAssets — the order of the CDO signature
+        cdo.withdraw(address(this), token, tokenAssets, baseAssets, receiver); // FIX: (tokenAmount, baseAssets), as CDO/Strategy expect
+        // (was: cdo.withdraw(address(this), token, baseAssets, tokenAssets, receiver);)
     }
```

**Why it stops the exploit.** The loss came from the Strategy sizing the payout with
`sUSDe.previewWithdraw(baseAssets)` while `baseAssets` held the sUSDe amount (100) instead of its
USDe value (150), so it sent ~66.67 sUSDe for the 150 JRT burned. With the arguments in order the
Strategy previews a 150 USDe withdrawal, which is 100 sUSDe at the 1.5 rate, and pays all 100 sUSDe
(150 USDe of value). The run's own harm check (`require(actualSUSDe < expectedSUSDe, ...)`) then
reverts with `should receive less sUSDe` and the run is rolled back. Replaying the same deposit and
withdrawal on the patched contracts returns exactly 100 sUSDe for 150 JRT.

**Provenance.** This is the fix Strata shipped in
[contracts-tranches commit 31d9b72](https://github.com/Strata-Money/contracts-tranches/commit/31d9b7248073652ce28d579d4511d5b93414c6be)
(the swap Cyfrin recommended; Cyfrin verified it). The same commit also changed `redeem()` to call
`super.redeem`, a separate bug; the PoC's `Tranche` has no `redeem`, so that part is not applied.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters.sol](patch/src/test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters.sol);
[test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters_patch.sol](test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 150 JRT burned, 60–70 sUSDe (~66.67) received for the 100 sUSDe requested |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `should receive less sUSDe`; replayed by hand, the 100 sUSDe withdrawal pays 100 sUSDe (150 USDe of value) for 150 JRT |
| `test_patched_partialWithdrawalsPayRequestedSUSDe` (functionality) | PASS: withdrawals of 40 and 60 sUSDe pay exactly 40 and 60 sUSDe and burn 60 and 90 JRT; the Strategy ends empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Tranche. "Go to the fix" stops on the `cdo.withdraw` call that now passes
`tokenAssets` before `baseAssets`.

## Sources

- [AuditVault #63222](https://github.com/Auditware/AuditVault/blob/main/findings/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters.md)
- [Cyfrin Strata Tranches v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-08-cyfrin-strata-tranches-v2.0.md)
- Fixed: Strata-Money/contracts-tranches@31d9b72
