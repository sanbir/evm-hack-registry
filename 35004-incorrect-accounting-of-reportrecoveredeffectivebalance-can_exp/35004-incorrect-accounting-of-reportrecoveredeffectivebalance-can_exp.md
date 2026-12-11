# Casimir: a 0.2 ETH slash recovery is omitted and finalizeReport underflows

> **Vulnerability classes:** `vuln/arithmetic/underflow`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can.md -->
<!-- date: 2024-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Report period 2 cannot finalize. The 0.2 ETH operator recovery is missing, and the withdrawal step underflows |
| **Vulnerable contract** | `CasimirManager.finalizeReport` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Recovered effective balance left out of rewards |

## TL;DR

Cyfrin's period-2 proof uses a 0.2 ETH slash that operators cover. `finalizeReport` builds rewards as 64 ETH and never adds `reportRecoveredEffectiveBalance`. After the swept-reward adjustment the balance is 31.8 ETH. Subtracting the 32 ETH withdrawal underflows. The report stays unfinalized. Adding the 0.2 ETH makes the same steps end at 0.

## The vulnerable code

```solidity
uint256 recovered = reportRecoveredEffectiveBalance;
int256 rewards = int256(64 ether); // @> VULN: reportRecoveredEffectiveBalance is omitted from rewards
bal -= 32 ether; // 31.8 ether - 32 ether underflows
```

The numbers are the report's period-2 column: start 32.1, rewards 64, change 63.9, swept 64.2, withdrawal 32. The fixed column uses rewards 64.2 and change 64.1 and ends at 0.

## Root cause

The slash reduces `latestActiveBalanceAfterFee`, and the operator collateral that covers it is tracked separately. Rewards never add that recovery back, so the later withdrawal does not fit.

## Preconditions

- Period 1 ended at `latestActiveBalanceAfterFee` 32.1 ETH and `latestActiveRewards` 0.1 ETH.
- Period 2 has `reportRecoveredEffectiveBalance` 0.2 ETH, swept rewards 64.2 ETH, and a 32 ETH withdrawal.
- Rewards without the recovery are 64 ETH.

## Attack walkthrough

1. Load the period-2 recovery.
2. Set rewards to 64 ETH.
3. Apply change and swept rewards. The balance is 31.8 ETH.
4. Subtract 32 ETH. The call reverts.
5. `finalized` is false. The fixed function on the same inputs returns 0 and sets `finalized`.

## Diagrams

```mermaid
flowchart TD
    A["Recovery of 0.2 ETH is stored"] --> B["VULN rewards stay 64 ETH"]
    B --> C["Balance after swept rewards is 31.8 ETH"]
    C --> D["Withdrawal of 32 ETH underflows"]
    D --> E["Report stays unfinalized"]
    B --> F["Fixed rewards of 64.2 ETH end at 0"]
```

## Impact

The pool cannot finalize the report. New validators cannot be activated and the next reporting period cannot start. The 0.2 ETH that operators posted to cover the slash is not credited to stakers in the buggy accounting. The control finalizes and leaves a 0 balance.

## Remediation

Add `reportRecoveredEffectiveBalance` to rewards before the change is applied. Casimir did this in commit eb31b4349e69eb401615e0eca253e9ab8cc0999d.

## Fix

**Add the recovered effective balance to rewards in finalizeReport.** `finalizeReport` now sets `rewards` to `int256(rewardsBuggy) + int256(recovered)`, so the 0.2 ETH that operators cover for the slash is counted in the period's rewards. Nothing else changes: the storage layout, the external interface and the `Exploit` contract are the same as in the PoC.

```diff
     function finalizeReport() external {
         uint256 recovered = reportRecoveredEffectiveBalance; // STORY: read recovery
-        int256 rewards = int256(rewardsBuggy); // @> VULN: reportRecoveredEffectiveBalance is omitted from rewards
+        int256 rewards = int256(rewardsBuggy) + int256(recovered); // FIX: the recovered effective balance is part of rewards
         recovered;
         int256 change = rewards - int256(activeRewards); // STORY: change
         uint256 bal = startBal + uint256(change); // STORY: reward adj
```

**Why it stops the exploit.** With the 0.2 ETH recovery, period 2's rewards are 64.2 ETH and the change is 64.1 ETH. The balance is 32.1 + 64.1 = 96.2 ETH, 32 ETH after the 64.2 ETH of swept rewards, and 0 after the 32 ETH withdrawal, instead of underflowing at 31.8 - 32. `finalizeReport` returns, `finalized` is true and `latestActiveBalanceAfterFee` is 0, the corrected column of Cyfrin's proof of concept. The run's `try` therefore succeeds, `bricked` stays false, and its `require(bricked, "finalized")` reverts.

**Provenance.** Cyfrin's recommended mitigation in the Casimir v2.0 report of 2024-07-10 ([report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-07-10-cyfrin-casimir-v2.0.md)): add `reportRecoveredEffectiveBalance` to the `rewards` calculation. Casimir answered "Fixed in eb31b43" and Cyfrin marked it verified, but the `casimirlabs/casimir-contracts` repository is no longer public (the commit URL returns 404), so the shipped diff could not be checked. The Remediation section above repeats Casimir's claim. This patch implements the recommendation in the PoC's model, a one-line change at the rewards assignment.

**Verified with Foundry.** Patched source: [patch/src/test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can.sol](patch/src/test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can.sol). Tests: [test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_patch.sol](test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_patch.sol). The control is the PoC's own test, [test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_exp.sol](test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_exp.sol).

```bash
cd 35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_report_finalization_underflows` (control, original code) | PASS: `finalizeReport` reverts, `bricked` is true, `finalized` is false |
| `test_control_recovered_balance_finalizes` (PoC's corrected formula) | PASS: balance 0, `finalized` true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `finalized`; the same period-2 state finalizes with `latestActiveBalanceAfterFee` 0 |
| `test_patched_finalizeMatchesCorrectedFormula` (functionality) | PASS: patched `finalizeReport` gives the same result as `finalizeReportFixed` (0) and sets `finalized` |
| `test_patched_noRecoveryUnchanged` (functionality) | PASS: with no recovery, rewards stay 64 ETH and a 31.8 ETH withdrawal ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the rewards line, where 64 ETH becomes 64.2 ETH.

## How to reproduce

```bash
cd 35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can.md
- Cyfrin Casimir report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-07-10-cyfrin-casimir-v2.0.md
- Fix: https://github.com/casimirlabs/casimir-contracts/commit/eb31b4349e69eb401615e0eca253e9ab8cc0999d
- Taxonomy: genome underflow, reward-calculation, known-pattern, permanent, fee-accounting, integer-bounds, reward-accounting. Tags severity/high, sector/staking, sector/infra, vuln/arithmetic/underflow, platform/cyfrin.

