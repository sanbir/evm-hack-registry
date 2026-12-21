# Burve Edge — the below-range ratio pays 0 instead of 5

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Burve |
| **Finding** | Pashov Audit Group, AuditVault 55208 |
| **Vulnerable code** | `Edge.calcLowerImplied` |
| **Harm** | For x=1000 and y=200 the quote pays 0 and 5 escrowed tokens stay in the edge. The corrected parentheses pay 5. |
| **Chain** | local synthetic |

## TL;DR

The code writes `(x << (128 / y)) << 64` where it meant `((x << 128) / y) << 64`. With y=200 the inner division is 0, so the stored value is `x << 64`. Interpreted as a Q192 number that pays 0. The reserve escrowed 5 tokens for the fair quote. They remain on the edge. The fixed expression pays all 5.

## The vulnerable code

```solidity
// @> VULN: parentheses shift x by (128 / y) instead of (x << 128) / y
uint256 xyX192 = (x << (128 / y)) << 64;
```

The report's fix is `uint256 xyX192 = ((x << 128) / y) << 64`.

## Root cause

The shift amount is `128 / y` rather than a shift of 128 followed by division by y. For any y above 128 the shift amount rounds to 0 and the ratio collapses to `x << 64`.

## Preconditions

The quote is the below-range branch the report names. x is 1000 and y is 200, both small enough that `(x << 128)` fits in a uint256. A reserve has escrowed the 5 tokens the corrected quote is worth. Anyone can request the quote.

## Attack walkthrough

1. Escrow 5 tokens onto the edge.
2. `payQuote(1000, 200)` evaluates the broken shift. `128 / 200` is 0.
3. `xyX192 >> 192` is 0, so the LP is paid nothing.
4. The edge still holds 5.
5. The same inputs with `((x << 128) / y) << 64` produce `5 << 192`, and the payout is 5.
6. That edge ends empty.

## Diagrams

```mermaid
flowchart TD
    A["Escrow 5 for the fair quote"] --> B["VULN: shift x by 128 divided by y"]
    B --> C["Q0 payout is 0"]
    C --> D["5 tokens remain on the edge"]
    D --> E["Fixed parentheses pay 5 and leave 0"]
```

## Impact

The LP who is owed 5 settlement tokens receives 0. Those 5 stay in the edge and are not available as the quote. The corrected formula pays the 5 and leaves no residue.

## Remediation

Parenthesize the shift and the division as `((x << 128) / y) << 64`.

## Fix

**Parenthesize the below-range ratio as `((x << 128) / y) << 64`.** `calcLowerImplied` shifts `x` by 128, divides by `y`, then shifts left by 64. That is the only change. The storage layout, the external interface, and the `fixedMath` branch (which already used this expression) stay as they are. This is the fix Burve shipped ([commit f383c7f](https://github.com/itos-finance/Burve/commit/f383c7f93cadc853d27a0722c5af908211c44f98)).

```diff
     function calcLowerImplied(uint256 x, uint256 y) public view returns (uint256 xyX192) {
         if (fixedMath) {
             return ((x << 128) / y) << 64;
         }
         // @> VULN: parentheses shift x by (128 / y) instead of (x << 128) / y
-        xyX192 = (x << (128 / y)) << 64;
+        xyX192 = ((x << 128) / y) << 64;
     }
```

**Why it stops the exploit.** `run()` escrows 5 ether and calls `payQuote(1000, 200)`. With the old parentheses the shift amount is `128 / 200`, which is 0, so the quote pays 0 and the 5 ether stays on the edge. The corrected value is `5 << 192`, so the quote pays 5 ether and the edge balance drops to 0. `run()` then requires `buggyPaid == 0` and reverts with `buggy payout`. The revert rolls the payout and the escrow back: the edge holds 0 and the reserve still holds both budgets, 10 ether.

**Provenance.** Pashov C-01 recommends `((x << 128) / y) << 64`. Burve applied that assignment in commit f383c7f. The same commit also corrects the matching parentheses in `calcUpperImplied` and `calcInnerImplied`, and multiplies the inner-range `b` term by `amplitude`. This model only contains `calcLowerImplied`, so only that assignment is changed. The comment above the line is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro.sol](patch/src/test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro.sol);
[test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro_patch.sol](test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_harm_and_control` (control, original code) | PASS: buggy payout 0, 5 ether stuck on the edge, the fixed-parentheses quote pays 5 ether and leaves that edge empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy payout`; edge holds 0, LP receives 0, reserve still holds 10 ether |
| `test_patched_quotePaysEscrow` (functionality) | PASS: `payQuote(1000, 200)` pays 5 ether and leaves the edge empty; `payQuote(200, 100)` pays 2 ether; the `fixedMath` branch returns the same ratios |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed edge. "Go to the fix" stops on the assignment that is now `((x << 128) / y) << 64`.

## How to reproduce

```bash
cd 55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md
