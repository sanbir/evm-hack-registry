# ULTI: the active-pumper bonus is 0.03 percent instead of 3 percent

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/arithmetic/precision-loss`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Pumper is paid 10003 ULTI instead of 10300; 297 ULTI stays in the distributor |
| **Vulnerable contract** | `Distributor.payActivePumper` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | A 3 percent bonus is divided by 10000 |

## TL;DR

The whitepaper pays active pumpers 3% of the guardian bonus. `ACTIVE_PUMPERS_BONUS_PERCENTAGE` is 3, and the code multiplies by `(10000 + 3) / 10000`. On a 10000 ULTI guardian bonus the pumper receives 10003. The intended payment is 10300. 297 ULTI remains in the distributor.

## The vulnerable code

```solidity
uint256 paid = guardianBonus * (10000 + ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 10000;
```

`ACTIVE_PUMPERS_BONUS_PERCENTAGE` is `ULTI_NUMBER / 10`, which is 3. Dividing by 100 treats that 3 as 3%. Dividing by 10000 treats it as 0.03%.

## Root cause

The bonus constant is a percent, and the formula scales it as basis points.

## Preconditions

- The guardian bonus is 10000 ULTI.
- The active-pumper percentage constant is 3.

## Attack walkthrough

1. The distributor holds the guardian bonus plus room for the 3% add-on.
2. The payout multiplies by 10003/10000.
3. The pumper receives 10003 ULTI.
4. 297 ULTI stays in the distributor. That is the missing 3% minus the 0.03% that was paid.

## Diagrams

```mermaid
flowchart TD
    A["Guardian bonus is 10000 ULTI"] --> B["Bonus constant is 3"]
    B --> C["Formula divides by 10000"]
    C --> D["Pumper is paid 10003"]
    D --> E["297 ULTI of the 3 percent bonus stays in the distributor"]
```

## Impact

Every active pumper is underpaid by almost the entire advertised bonus. This run short-pays 297 ULTI on a 10000 ULTI guardian bonus.

## Fix

**Scale the active-pumper bonus with a 100 denominator.** `allocate` multiplies the guardian bonus by `(100 + ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 100`. The constant 3 is treated as 3 percent. Storage layout and the external interface are unchanged. This is the formula the deployed ULTI contract uses ([verified source](https://etherscan.io/address/0xf576e1f09e2eb4992d5ffdf68bec4ea489fa417d#code)).

```diff
     function allocate(address contributor, uint256 bonus) external returns (uint256 paid) {
         if (isActivePumper[contributor] && bonus > 0) {
-            paid = bonus * (10000 + ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 10000; // @> VULN: denominator 10000 turns the +3 bonus into 0.03%
+            paid = bonus * (100 + ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 100; // FIX: denominator 100 treats the +3 bonus as 3 percent
             // FIX: paid = bonus * (100 + ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 100;
         }
         lastPaid = paid;
```

**Why it stops the exploit.** The harm is the short payout: a 10000 ULTI guardian bonus paid 10003 ULTI, leaving 297 ULTI in the distributor. With the fix, `allocate` pays 10300 ULTI. The run's check that `lastPaid` is the short 10003 (`require(..., "paid")`) reverts, the whole run is rolled back, the pumper holds 0 ULTI and the distributor keeps its 10300. Re-running `allocate` on that same state pays 10300 to the pumper and leaves 0 in the distributor.

**Provenance.** Pashov H-01 recommended changing the denominator from 10000 to 100 ([report](https://github.com/pashov/audits/blob/master/team/md/ULTI-security-review-November.md)). The `ulti-org/ulti-protocol-contract` repository is not publicly readable, so the fixes-review commit cannot be cited. The deployed verified ULTI contract at `0xf576e1f09e2eb4992d5ffdf68bec4ea489fa417d` uses `bonus * (100 + ULTIShared.ACTIVE_PUMPERS_BONUS_PERCENTAGE) / 100`. The patch applies that shipped formula to this reduction's `allocate`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou.sol](patch/src/test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou.sol); [test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou_patch.sol](test/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bonus_is_297_short` (control, original code) | PASS: pumper receives 10003 ULTI, distributor keeps 297 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid`; after the revert the pumper holds 0 and the distributor still holds 10300; a follow-up `allocate` pays 10300 |
| `test_patched_activePumperGetsThreePercent` (functionality) | PASS: an active pumper receives 10300 on a 10000 bonus; an inactive contributor still receives 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed distributor. "Go to the fix" stops on the bonus line that now divides by 100.

## How to reproduce

```bash
cd 43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43912-h-01-wrong-active-pumper-bonus-calculation-pashov-audit-grou.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/ULTI-security-review-November.md
