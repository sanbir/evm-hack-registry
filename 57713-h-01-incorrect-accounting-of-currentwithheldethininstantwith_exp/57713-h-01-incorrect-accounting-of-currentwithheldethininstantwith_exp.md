# Mystic Finance: instant withdraw leaves currentWithheldETH unchanged and pays the fee out

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/fee-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith.md -->
<!-- date: 2026-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice is paid 1,000 ETH. The fair instant payout is 900. She is overpaid by 100, and currentWithheldETH stays 1,000 |
| **Vulnerable contract** | `StPlumeMinter.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (Alice) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Instant path adds the withdrawal it should only subtract |

## TL;DR

On the instant path the contract sets `withdrawn = amount`, adds `withdrawn` to `currentWithheldETH`, then subtracts `amount`. The withheld balance does not change. The transfer pays `withdrawn`, so the 10 percent instant fee is not kept. Alice withdraws 1,000 and receives 1,000. The fair payout is 900. The books still show 1,000 withheld. The control subtracts the amount once, pays 900, and keeps the 100 fee.

## Background

Kann's review of Mystic Finance liquid staking, H-01. Instant redemptions are paid from ETH already held in `currentWithheldETH`. The code still adds `withdrawn` as if new ETH had arrived from staking, then subtracts `amount`. The team fixed it. This reduction uses a 10 percent fee (`1,000 / 10,000`) and a 1,000 ETH withheld balance.

## The vulnerable code

```solidity
fee = amount * INSTANT_REDEMPTION_FEE / RATIO_PRECISION;
withdrawn = amount;
uint256 cachedWithheldETH = currentWithheldETH;
// @> VULN: instant path adds withdrawn and then subtracts amount, so currentWithheldETH does not fall
currentWithheldETH += withdrawn;
withHoldEth += fee;
currentWithheldETH -= amount;
uint256 payout = withdrawn;
```

The fair payout is `amount - fee`.

## Root cause

The instant branch pretends staking just delivered `amount` of new ETH. That ETH was already inside `currentWithheldETH`. Adding it and then subtracting `amount` cancels out. Paying `withdrawn` instead of `amount - fee` sends the fee to the user as well.

## Preconditions

- `currentWithheldETH` is 1,000 and the contract holds 1,000 ETH.
- `INSTANT_REDEMPTION_FEE` is 1,000 and `RATIO_PRECISION` is 10,000, so the fee on 1,000 is 100.
- The withdrawal amount is less than or equal to the withheld balance, so the instant branch runs.

## Attack walkthrough

1. The withheld balance is funded with 1,000.
2. Alice withdraws 1,000. The fee is 100 and `withdrawn` is set to 1,000.
3. `currentWithheldETH` is increased by 1,000 and then decreased by 1,000. It is still 1,000.
4. The transfer pays 1,000. The fair payout is 900. Alice is overpaid by 100.
5. The control subtracts 1,000 once, pays 900, and leaves `withHoldEth` at 100 with the withheld balance at 0.

## Diagrams

```mermaid
flowchart TD
    A["Withheld ETH starts at 1000"] --> B["Alice instant-withdraws 1000"]
    B --> C["Fee is 100 and withdrawn is set to 1000"]
    C --> D["VULN adds 1000 and then subtracts 1000"]
    D --> E["Withheld balance stays 1000"]
    E --> F["Alice is paid 1000 instead of the fair 900"]
    B --> G["Control subtracts 1000 once"]
    G --> H["Control pays 900 and keeps the 100 fee"]
```

## Impact

Alice receives 1,000 ETH. The fair instant redemption is 900 ETH, so she is overpaid by 100 ETH. `currentWithheldETH` is still 1,000 after the withdrawal, which is 1,000 higher than the balance the instant path should have left. The control pays 900 and clears the withheld balance.

## Remediation

On the instant path, do not add `withdrawn` before subtracting `amount`. Transfer `amount - fee`, and account the fee in `withHoldEth`.

## Fix

**Subtract instant withdrawals from currentWithheldETH and pay amount minus the fee.** The
instant branch of `withdraw()` now runs `currentWithheldETH -= amount`, and the transfer pays
`amount - fee` instead of `withdrawn`. The add/subtract pair after the branch is left as it is.
Storage layout and interface are unchanged. The subtraction is the line Mystic Finance added in
its remediation commit
([bde77bc](https://github.com/mystic-finance/Liquid-Staking/commit/bde77bc4e41e8e8084579f098dbecda38b36d87e)).

```diff
         if (amount <= currentWithheldETH) {
             fee = amount * INSTANT_REDEMPTION_FEE / RATIO_PRECISION;
             withdrawn = amount;
+            currentWithheldETH -= amount; // FIX: instant payouts come out of the withheld ETH
         } else {
             fee = 0;
             withdrawn = 0;
         }
         uint256 cachedWithheldETH = currentWithheldETH;
         cachedWithheldETH = cachedWithheldETH;
-        // @> VULN: instant path adds withdrawn and then subtracts amount, so currentWithheldETH does not fall
+        // instant path: adding withdrawn and subtracting amount cancel out; the FIX line above does the real subtraction
         currentWithheldETH += withdrawn;
         withHoldEth += fee;
         currentWithheldETH -= amount;
-        uint256 payout = withdrawn;
+        uint256 payout = amount - fee; // FIX: pay the amount net of the instant fee
         ethToken.transfer(recipient, payout);
```

**Why it stops the exploit.** On the instant path `+= withdrawn` and `-= amount` cancel out, so
the withdrawal never left the books. The new line removes it once: a 1,000 instant withdrawal
takes `currentWithheldETH` from 1,000 to 0. The transfer now sends 900, and the 100 fee stays in
the minter, matching `withHoldEth`. The PoC's `run()` requires the withheld balance to still be
1,000 after the withdrawal. It is 0, so the run reverts with `withheld unchanged` and is rolled
back: Alice is not overpaid.

**Provenance.** Kann's report marks H-01 as fixed but gives no code. Mystic Finance's remediation
commit bde77bc (2025-06-08, after the 8 June 2025 report on audited commit `a7a86bd`) adds
`currentWithheldETH -= amount;` to the instant branch of `stPlumeMinter.withdraw()`. The patch
adopts that line and leaves out the same commit's unrelated deficit handling. The real contract
already paid `amount - fee` (`amountToWithdraw`) at the audited commit. Only this PoC's reduction
pays `withdrawn`, so the patch also restores `amount - fee`, the fair payout the PoC itself
computes. The real finding is the accounting error: over many instant withdrawals the withheld
pool is over-reported, which can lead to over-withdrawals or failed withdrawals later.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith.sol](patch/src/test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith.sol);
[test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith_patch.sol](test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overpays_and_keeps_withheld` (control, original code) | PASS: Alice is paid 1,000 against a fair 900, withheld ETH stays 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `withheld unchanged`, Alice gets 0; the same calls made directly pay 900, keep the 100 fee, withheld ETH goes to 0 |
| `test_patched_instantWithdrawalsTrackWithheld` (functionality) | PASS: withdrawals of 400 and 600 take withheld ETH 1,000 → 600 → 0, pay 360 and 540, and the minter holds the 100 in fees |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed minter. "Go to the fix" stops on the new subtraction in the instant
branch.

## How to reproduce

```bash
cd 57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith_exp
forge test -vv
```

`test_exploit_overpays_and_keeps_withheld` asserts a payout of 1,000, a fair payout of 900, an unchanged withheld balance, and a 100 overpayment. `test_control_pays_nine_hundred` asserts a 900 payout, a withheld balance of 0, and 100 kept as the fee. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith.md
- Kann report: https://github.com/Kann-Audits/Kann-Audits/blob/main/reports/md-format/private-audits-reports/Mystic%20Finance.md
- Review PDF dated 2026-05-11: https://github.com/Kann-Audits/Kann-Audits/blob/main/reports/pdf-format/MysticFinance-security-review-2026-05-11.pdf
