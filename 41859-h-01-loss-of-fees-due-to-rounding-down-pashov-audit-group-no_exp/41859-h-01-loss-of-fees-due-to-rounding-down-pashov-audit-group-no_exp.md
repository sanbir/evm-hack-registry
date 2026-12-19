# TitanX Farms — 1 USDC of collected fees is credited as 0

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/arithmetic/rounding · vuln/logic/fee-calculation

> **Reproduction:** cheatcode-free local synthetic. `FarmKeeper.collectFees` keeps the audited `mulDiv(amount, SCALE_FACTOR, liquidity)` update. Full trace: [output.txt](output.txt). PoC: [test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_exp.sol](test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no.md -->
<!-- date: 2024-10 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/farm` · `sector/stable` · `platform/pashov` · `has/github` · `severity/high` · genome: `precision-loss` · `variant` · `fee-theft` · `integer-bounds`

## Key info

| | |
|---|---|
| **Protocol** | TitanX Farms |
| **Finding** | Pashov TitanX review H-01, AuditVault 41859 |
| **Vulnerable code** | `FarmKeeper._collectFees` |
| **Harm** | 1 USDC (1_000_000 units) is collected from the pool into the keeper. `accFeePerShare` increases by 0. The LP who owns the whole 2e18 liquidity position is paid 0. Shortfall is 1 USDC |
| **Chain** | local synthetic |

## TL;DR

Fee per share is `amount * 1e12 / liquidity`. USDC has 6 decimals, so a 1 USDC fee is `1e6`. Liquidity above `1e18` makes that product round to 0. `updateFarm` is permissionless, so anyone can collect the fee into the keeper at the moment it rounds away. The tokens leave the pool and no LP can claim them. Here the numbers are exactly the report's threshold: liquidity `2e18`, fee `1e6`, accrual `0`, claim `0`, shortfall `1_000_000`.

## The vulnerable code

Audited else branch (`dragon-software-devs/TitanX-Farms` @ `181af1ff`, `FarmKeeper._collectFees`). `Constants.SCALE_FACTOR` is `1e12`. The token is not a buy-and-burn input, so the fee is supposed to accrue to LPs:

```solidity
} else {
    // @> VULN: 1e6 * 1e12 / 2e18 rounds to 0, so the collected fee is not credited to LPs
    farm.accFeePerShareForToken0 += Math.mulDiv(amount0, Constants.SCALE_FACTOR, liquidity);
}
```

```solidity
// FIX: uint256 internal constant SCALE_FACTOR = 1e18;
// 1e6 * 1e18 / 2e18 = 500_000, and liquidity * acc / SCALE pays the 1e6 back.
```

The claim used by LPs is the usual per-share payout: `liquidity * accFeePerShare / SCALE_FACTOR`. With `acc` still 0 that payout is 0.

## Root cause

`1e12` is not enough magnitude for a 6-decimal token once liquidity exceeds `1e18`. The report's extreme is `1e6 * 1e12 / 1e38`, which is also 0. The same zero appears as soon as liquidity passes `1e18`: `1e6 * 1e12 / 2e18 = 1e18 / 2e18 = 0`. Collection and accrual are one function, so the tokens move even though the integer division credits nothing.

## Preconditions

The farm's liquidity is `2e18`, above the report's `1e18` line and far below the uint128 maximum. The collected token is 6-decimal USDC and is not flagged as a buy-and-burn input. A swap or donation has produced a `1e6` fee (1 USDC) sitting in the position. Anyone may call the update that collects it.

## Attack walkthrough

1. The input-token flag is false, so the LP branch will run.
2. The pool approves the keeper for 1_000_000.
3. `mulDiv(1_000_000, 1e12, 2e18)` is 0. That is the quote before the state change.
4. `collectFees` pulls 1_000_000 from the pool into the keeper.
5. `accFeePerShareForToken0` increases by 0.
6. The LP claim is `2e18 * 0 / 1e12 = 0`.
7. The keeper still holds 1_000_000. The pool holds 0. The shortfall is 1_000_000, which is the fee that should have been paid.

The control uses `SCALE_FACTOR = 1e18` on the same fee and the same liquidity. The accumulator becomes 500_000. The claim pays 1_000_000 and the keeper is left at 0.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 1 USDC of fees and liquidity is 2e18"] --> B["Anyone calls collectFees"]
    B --> C["1 USDC is transferred into the keeper"]
    C --> D["accFeePerShare increases by mulDiv of amount, 1e12, and liquidity"]
    D --> E["That division is 0"]
    E --> F["LP claim pays 0 and the 1 USDC stays stuck"]
```

## Impact

Every collection that lands in this range deletes that fee for LPs. One call here destroys 1 USDC. Calling `updateFarm` whenever the pending fee is still a single USDC, which the report says anyone can do, repeats the loss for as long as liquidity stays above 1e18. The fees are not redirected to the caller. They sit in the keeper with an accumulator that will never pay them out.

## Remediation

Raise `SCALE_FACTOR` to `1e18`, which is the report's recommendation. With that scale the same 1 USDC and the same 2e18 liquidity accrue 500_000 per share and the full position claims 1_000_000. Skip the transfer when the per-share delta would be 0, so a dust fee stays in the position until it is large enough to count.

## Fix

**Scale collected fees by 1e18 instead of 1e12.** `FarmKeeper.SCALE_FACTOR` changes from `1e12` to `1e18`. Accrual and the LP claim already divide by that constant, so both sides move together. Storage layout and the external interface stay as they are. This is the fee scale TitanX shipped on [FarmKeeper](https://etherscan.io/address/0x52C1cC79fbBeF91D3952Ae75b1961D08F0172223#code): fees use `Constants.SCALE_FACTOR_1E18`, and incentive rewards stay on `SCALE_FACTOR_1E12`. This file only models the fee path.

```diff
 contract FarmKeeper {
-    /// Audited Constants.SCALE_FACTOR.
-    uint256 public constant SCALE_FACTOR = 1e12;
+    /// Fee per share. The deployed FarmKeeper uses 1e18 for fees.
+    uint256 public constant SCALE_FACTOR = 1e18;
```

```diff
         } else {
-            // @> VULN: 1e6 * 1e12 / 2e18 rounds to 0, so the collected fee is not credited to LPs
+            // 1e6 * 1e18 / 2e18 = 500_000, so the collected fee is credited to LPs.
             accFeePerShareForToken0 += mulDiv(amount0, SCALE_FACTOR, liquidity);
-            // FIX: SCALE_FACTOR = 1e18. Then 1e6 * 1e18 / 2e18 = 5e5, and the LP claim returns 1e6.
+            // liquidity * acc / SCALE_FACTOR pays that 1_000_000 back to the LP.
         }
```

**Why it stops the exploit.** The run quotes `mulDiv(1_000_000, SCALE_FACTOR, 2e18)` before it collects. That quote is 500_000, so `require(quote == 0)` reverts with `quote did not round to 0`. `collectFees` never runs. The pool still holds 1_000_000 and the keeper holds 0. On the patched keeper, one collection of 1_000_000 credits `accFeePerShareForToken0` by 500_000. A second credits another 500_000 (accumulator 1_000_000) and the claim pays 2_000_000.

**Provenance.** Pashov H-01 recommended raising `SCALE_FACTOR` to 18 ([TitanX security review](https://github.com/pashov/audits/blob/master/team/md/TitanX-security-review.md)). The report names fixes-review commit `e7d6476452e2aa4b937f292da906c65e427e0962`, and the [PDF](https://titanfarms.win/Pashov_Farms_Audit.pdf) marks H-01 Resolved. That GitHub tree is no longer public. The deployed FarmKeeper accrues and pays fees with `Constants.SCALE_FACTOR_1E18`. The Remediation section also suggests skipping the transfer when the per-share delta would be 0. The recommendation and the deployed keeper change the scale only, and so does this patch. A 1-unit fee at liquidity 2e18 still rounds to 0 (`1 * 1e18 / 2e18`). The reported 1 USDC case pays in full.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no.sol](patch/src/test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no.sol);
[test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_patch.sol](test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_usdc_fee_accrues_as_zero` (control, original code) | PASS: 1_000_000 collected, acc delta 0, LP claim 0, shortfall 1_000_000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `quote did not round to 0`; pool still holds 1_000_000, keeper holds 0, acc stays 0 |
| `test_patched_feePerSharePaysTheCollectedUsdc` (functionality) | PASS: quote 500_000; two 1 USDC fees accrue to 1_000_000 and pay 2_000_000; the input-token branch records 1_000_000 and pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed keeper. "Go to the fix" stops on the `SCALE_FACTOR` read that now returns 1e18.

## How to reproduce

```bash
cd 41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/TitanX-security-review.md
- Reviewed tree: https://github.com/dragon-software-devs/TitanX-Farms/tree/181af1ffd7a8bcfe57c0bdeadccabf1b709619a9
