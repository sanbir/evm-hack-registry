# Past Abacus closures fill the adjustment quota and skip 30 ether of losses

> **Vulnerability classes:** `vuln/logic/missing-check` · `vuln/logic/incorrect-state-transition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.md -->
<!-- date: 2023-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 30 ether of closure losses not applied. Withdrawal is 120 ether instead of 90 |
| **Vulnerable contract** | `Vault.adjustTicketInfo` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Out-of-range closure counts as an adjustment |

## TL;DR

The trader buys at epoch 6 with value 100 ether. Closures D, E, and F inside the position are 10 ether losses. G and H are 10 ether profits. Calling `adjustTicketInfo` on past closures A, B, and C increments `adjustmentsMade` and returns before the pnl. Together with G and H the counter reaches 8, the sell is allowed, and the trader withdraws 120 ether. The control vault does not count past ids. Applying D, E, F, G, and H pays 90 ether and leaves the 30 ether of losses in the vault.

## Background

OtterSec's Abacus review, published 30 October 2023. `adjustTicketInfo` increments `adjustmentsMade` and returns when `trader.startEpoch > epochOfClosure`. The report's steps are three past closures, then only the profitable new closures, then a sell once the counter matches `adjustmentsRequired`.

## The vulnerable code

```solidity
adjustmentsMade[user][nonce]++; // @> VULN: a past closure counts and skips internalAdjustment
// FIX: do not increment adjustmentsMade when epoch < startEpoch
return true;
```

The change that removes the harm:

```diff
- adjustmentsMade[user][nonce]++;
- return true;
+ return false;
```

## Root cause

The quota does not care which closure was adjusted. A past id is enough to increment it, and the early return skips `internalAdjustment`. The in-range losses are simply never submitted.

## Preconditions

- Purchase sets `adjustmentsMade` to 3 and `adjustmentsRequired` to 8.
- Past epochs are 1, 2, and 3. The position starts at epoch 6 and unlocks at epoch 10.
- The vault holds 120 ether, which is enough to pay the inflated value.

## Attack walkthrough

1. Past ids 1, 2, and 3 each increment the counter and return.
2. Ids 7 and 8 add 10 ether of profit each. Value is 120 ether.
3. `sell` sees 8 adjustments and transfers 120 ether.
4. The control ignores the past ids, applies the three losses, and pays 90 ether.

## Diagrams

```mermaid
flowchart TD
    A["Position bought at epoch 6 with value 100"] --> B["Past closures A B and C are submitted"]
    B --> C["VULN each past id increments the quota and skips pnl"]
    C --> D["Only profits G and H are applied"]
    D --> E["Sell pays 120 ether instead of 90"]
    B --> F["Control ignores past ids and pays 90 ether"]
```

## Impact

The seller receives 30 ether more than the position is worth after D, E, and F. That 30 ether is the loss the vault should have kept.

## Remediation

Do not increment `adjustmentsMade` for a closure whose epoch is before `startEpoch`. The OtterSec patch removed the early return; this reduction refuses to count the past id at all, which is what stops the quota from being filled without the losses.

## Fix

**Stop past closures from counting toward adjustmentsMade.** In `adjustTicketInfo`, a closure
whose epoch is before the trader's `startEpoch` now returns `false` before `adjustmentsMade` is
incremented. Closures after `unlockEpoch` still count as no-ops, and in-range closures are
unchanged. Storage layout, interface and line numbers stay the same.

```diff
         bool outOfRange = trader.unlockEpoch < epoch || trader.startEpoch > epoch;
         if (outOfRange) {
             if (!enforceRange) {
-                adjustmentsMade[user][nonce]++; // @> VULN: a past closure counts and skips internalAdjustment
-                // FIX: do not increment adjustmentsMade when epoch < startEpoch
+                if (trader.startEpoch > epoch) return false; // FIX: a past closure was counted at purchase
+                adjustmentsMade[user][nonce]++; // closures after unlockEpoch still count as no-ops
                 return true;
             }
             return false;
```

**Why it stops the exploit.** The attack fills three of the five open slots in the quota with
past closures A, B and C. With the fix each of them returns `false` and the counter stays at 3.
After the profitable closures G and H it is 5, not 8, so `sell()` reverts with `open` and the
whole run is rolled back: nothing is paid and the vault keeps its 120 ether. The only way to
reach 8 is to adjust all five in-range closures, losses included, which pays the fair 90 ether.

**Provenance.** OtterSec recommended removing the `trader.startEpoch > _epochOfClosure`
condition from the early return, and Abacus did that in commit `e25baa9` (the diff is in the
OtterSec report, reproduced in the
[AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.md)).
In the real contract a past closure then falls through to `internalAdjustment`, which this
reduction does not model: here the fall-through path increments the counter and applies a pnl
of 0, so the shipped change copied verbatim would still let past ids fill the quota. The patch
keeps the intent of the shipped fix (a past closure no longer stands in for an adjustment) and
implements it by not counting the past id, which is what the control vault does. The shipped fix did not remove the early return as a
whole, as the Remediation section above puts it: closures after `unlockEpoch` still return early.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.sol](patch/src/test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.sol);
[test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no_patch.sol](test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraws_120_instead_of_90` (control, original code) | PASS: quota reaches 8, seller withdraws 120 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `open`; vault keeps 120 ether, seller gets 0 |
| `test_patched_pastClosuresDoNotCount` (past ids ignored) | PASS: ids 1 to 3 return `false`, counter stays 3, G and H bring it to 5 and `sell()` reverts |
| `test_patched_honestSellerGetsFairValue` (functionality) | PASS: all five in-range closures adjusted, quota 8, seller paid 90 ether, 30 ether stays in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the past closure that now returns
without counting.

## How to reproduce

```bash
cd 48701-bypass-internaladjustment-by-using-past-closures-ottersec-no_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.md
- OtterSec report: https://osec.io/reports/d8d3097b-0974-469d-b8cc-b59f905c9704
- Fix commit noted in the finding: e25baa9
