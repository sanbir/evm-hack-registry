# Roots TroveManager — openTrove writes stale totalActiveDebt

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Roots TroveManager |
| **Finding** | Pashov Audit Group H-02, AuditVault 55112 |
| **Vulnerable code** | `TroveManager.openTrove` |
| **Harm** | Recorded debt 1500 and 500 borrowed. Fair debt is 1600, which the fresh path rejects. |
| **Chain** | local synthetic |

## TL;DR

`openTrove` copies `totalActiveDebt` into `supply`, then accrues interest, then stores `supply + newDebt`. The interest written by the accrual is thrown away. Starting from 1000 with 100 of pending interest and a new composite debt of 500, the function records 1500 and mints 500 debt tokens. The fair total is 1600. The system cap is 1599, so a write that uses the post-interest total reverts and mints nothing.

## The vulnerable code

```solidity
uint256 supply = totalActiveDebt;
_accrueActiveInterests();
uint256 base = useFreshSupply ? totalActiveDebt : supply;
// @> VULN: base is the pre-interest cache, so this sum drops the 100 interest
uint256 _newTotalDebt = base + compositeDebt;
require(_newTotalDebt + defaultedDebt <= maxSystemDebt, "Collateral debt limit reached");
totalActiveDebt = _newTotalDebt;
```

Inside `_accrueActiveInterests`, `totalActiveDebt = currentDebt + activeInterests` runs, and the assignment above replaces it.

## Root cause

The cache is taken before the accrual and used after it. The cap check and the stored total both miss the interest that the same transaction just added, so a trove that should hit `maxSystemDebt` still opens.

## Preconditions

`totalActiveDebt` is 1000, pending interest is 100, `maxSystemDebt` is 1599, and the new composite debt is 500. No price or collateral ratio is involved. The debt token balance of the manager is what gets transferred.

## Attack walkthrough

1. `openTrove(500)` caches supply 1000.
2. Accrual adds 100, so the live total is 1100.
3. The function stores `1000 + 500 = 1500` and transfers 500 debt tokens.
4. Fair debt is `1000 + 100 + 500 = 1600`, which is above the cap.
5. The fresh manager reverts. Its `totalActiveDebt` rolls back to 1000 and it pays nothing.

## Diagrams

```mermaid
flowchart TD
    A["Cache totalActiveDebt at 1000"] --> B["Accrual adds 100"]
    B --> C["VULN: store 1000 plus 500"]
    C --> D["Debt recorded as 1500 and 500 is borrowed"]
    D --> E["Fair total 1600 is over the cap and the fresh open reverts"]
```

## Impact

The system undercounts debt by the 100 of interest and still mints 500 new debt that the cap should have refused. The recorded number is 1500 against a fair 1600. Using the post-interest total blocks the open.

## Remediation

Set `totalActiveDebt` from the value after `_accrueActiveInterests()`, not from the cached `supply`.

## Fix

**Add new debt to the post-interest totalActiveDebt.** `openTrove` adds `compositeDebt` to `totalActiveDebt` after `_accrueActiveInterests()`. The pre-accrual cache is gone. The constructor, the `useFreshSupply` flag, and the other state variables stay as they were; `openTrove` no longer reads the flag.

```diff
     function openTrove(uint256 compositeDebt) external returns (uint256 written) {
-        uint256 supply = totalActiveDebt;
         _accrueActiveInterests();
-        uint256 base = useFreshSupply ? totalActiveDebt : supply;
-        // @> VULN: base is the pre-interest cache, so this sum drops the 100 interest
-        uint256 _newTotalDebt = base + compositeDebt;
+        // Post-interest total. The cap and the stored debt include interest accrued in this call.
+        uint256 _newTotalDebt = totalActiveDebt + compositeDebt;
         require(_newTotalDebt + defaultedDebt <= maxSystemDebt, "Collateral debt limit reached");
         totalActiveDebt = _newTotalDebt;
         debtToken.transfer(msg.sender, compositeDebt);
```

**Why it stops the exploit.** `run()` still calls `openTrove(500)` from `totalActiveDebt` 1000 with 100 of pending interest. Accrual makes the total 1100, and 1100 + 500 = 1600. That is above `maxSystemDebt` (1599), so the call reverts with `Collateral debt limit reached`. The whole `run()` rolls back: `totalActiveDebt` stays 1000, pending interest stays 100, the caller's debt-token balance stays 0, and the manager still holds the 500 it was minted. An open of 499, whose fair total is 1599, still succeeds and records 1599.

**Provenance.** Pashov Audit Group H-02 recommends taking `totalActiveDebt` after interest accrual instead of a cache taken before it ([Roots security review, 2025-02-09](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md)). The report PDF marks H-02 Resolved and the markdown cites fixes-review commit `ce3f41d9d96211fdcd6fb4a68510fa8195c90637` on `roots-fi/roots-core`. That repository is not public, so this patch follows the written recommendation on the synthetic reduction. The full `TroveManager` also passes the pre-accrual total into `_updateIntegrals`; this model has no integral, so the cache is removed rather than kept for that call.

**Verified with Foundry.** The patched copy is [patch/src/test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre.sol](patch/src/test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre.sol). [test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre_patch.sol](test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre_patch.sol) runs the same `Exploit` against it.

```bash
cd 55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stale_debt_lets_an_over_cap_trove_open` (control, original code) | PASS: recorded 1500, fair 1600, borrowed 500 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Collateral debt limit reached`; `totalActiveDebt` 1000, pending interest 100, borrowed 0, manager keeps 500 |
| `test_patched_underCapOpenIncludesInterest` (functionality) | PASS: open of 499 records 1599 and pays 499; a further 1 reverts and transfers nothing; open of 400 with the other flag records 1500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the sum that adds the new debt to the post-interest total, which the cap then rejects.

## How to reproduce

```bash
cd 55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md
