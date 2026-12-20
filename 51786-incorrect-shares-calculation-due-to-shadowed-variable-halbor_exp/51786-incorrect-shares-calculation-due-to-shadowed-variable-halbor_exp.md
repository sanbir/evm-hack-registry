# A shadowed day count skips the share decay

> **Vulnerability classes:** vuln/logic/variable-shadow · vuln/defi/share-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A stake of 10000 mints 10000 shares. Two days of the 9965/10000 decay mint 9930. The extra is 70 |
| **Vulnerable contract** | `Vault.preview` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `daysSinceLastDeposit` is declared again inside the if, so the decay loop reads the outer 0 |

```mermaid
flowchart TD
    A["Two days have elapsed and the stake is 10000"] --> B["The inner declaration computes 2"]
    B --> C["VULN the outer variable stays 0 and the decay loop does not run"]
    C --> D["The mint is 10000"]
    B --> E["Control runs the loop twice"]
    E --> F["The mint is 9930"]
```

## TL;DR

`_deposit` sets `daysSinceLastDeposit` to 0 and then declares a second variable with the same name inside the `if`. The loop later reads the outer variable, which is still 0, so `r = (r * 9965) / 10000` never runs.

Two elapsed days and a stake of 10000 mint 10000 shares. The same loop run twice leaves a rate of 9930 and a mint of 9930. The extra shares are 70.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
uint256 daysSinceLastDeposit = 0;
if (elapsedDays > 0) {
    uint256 daysSinceLastDeposit = elapsedDays > 599 ? 599 : elapsedDays;
}
outerDays = daysSinceLastDeposit;
for (uint256 i = 0; i < daysSinceLastDeposit; i++) {
    r = (r * 9965) / 10000;
}
rate = r; // @> VULN: the loop saw the outer 0, so the rate is still 10000
```

## Impact

A second deposit does not decay the share rate. A 10000 stake receives 70 shares more than two days of the quoted multiplier allow.

## Fix

**Assign the elapsed day count to the outer `daysSinceLastDeposit`.** `preview` now writes the capped elapsed days into the existing variable instead of declaring a second one inside the `if`. Storage layout and the external interface are unchanged. This is the change Halborn recommended, and the published `StakingVault._deposit` already assigns `daysSinceLastDeposit` without redeclaring it ([src/StakingVault.sol](https://github.com/altcoinist-com/contracts/blob/master/src/StakingVault.sol)).

```diff
         if (elapsedDays > 0) {
-            uint256 daysSinceLastDeposit = elapsedDays > 599 ? 599 : elapsedDays;
+            daysSinceLastDeposit = elapsedDays > 599 ? 599 : elapsedDays;
             innerDays = daysSinceLastDeposit;
         }
```

**Why it stops the exploit.** `run()` calls `preview(2, 10000 ether)`. On the original code the inner declaration left the outer `daysSinceLastDeposit` at 0, the decay loop did not run, and the mint was 10000 ether. With the fix the assignment stores 2, the loop multiplies by 9965/10000 twice, and the mint is 9930 ether. `run()` then hits `require(minted == STAKE, "no decay")` and reverts, so the 70 extra shares are never written. A fresh patched `preview(2, 10000 ether)` returns 9930 ether, `outerDays` is 2, and `rate` is 9930.

**Provenance.** Halborn recommended removing the inner `uint256` so the outer `daysSinceLastDeposit` is updated. The finding and the Halborn PDF in `altcoinist-com/contracts` record **SOLVED**, with remediation hash `3a82adceeb2934e25b2996f2382b1294fc20afce`. That hash is not in the public GitHub history. The published `src/StakingVault.sol` already uses the recommended assignment (`daysSinceLastDeposit = Math.min(...)` with no inner redeclaration). The patch applies that same assignment to this PoC's `preview`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor.sol](patch/src/test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor.sol); [test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor_patch.sol](test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_decay_loop_does_not_run` (control, original code) | PASS: mint 10000 ether, outer days 0, 70 extra shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no decay`; a fresh preview mints 9930 ether, `outerDays` is 2, `rate` is 9930, sink extra shares 0 |
| `test_patched_previewDecaysAndCapsElapsedDays` (functionality) | PASS: 0 elapsed days mint the full stake; 2 days mint 9930 ether; 600 elapsed days cap at 599 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `Vault`. "Go to the fix" stops on the assignment that now writes the elapsed days into the outer `daysSinceLastDeposit`.

## How to reproduce

```bash
cd 51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor_exp
forge test -vv
```

`test_exploit_decay_loop_does_not_run` asserts a mint of 10000 and an outer day count of 0. `test_control_two_days_mint_9930` asserts 9930.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor.md
- Halborn report: Altcoinist staking
