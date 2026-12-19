# Borrow fee truncates 10.9999% utilization to 10% and underpays LPs

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/defi/fee-underpayment

> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | LPs receive 9467.28e18 of collateral for one year. The fair fee is 11281.83174378e18. The shortfall is 1814.55174378e18 |
| **Vulnerable contract** | `FeeEngine.charge` (reduction of `utilization` / `scale` / `apply`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Whole-percent utilization, then an integer fee rate, understates the borrow fee |

## TL;DR

`utilization` returns `interest / (reserves / 100)`. Open interest of `1_099_999e18` against reserves of `10_000_000e18` is 10.9999% and is stored as 10. `scale(65, 10)` is `(65 * 10) / 100 = 6`, not 7.14999. `apply` then pays `collateral * rate * 15_778_800 / 1e9`. On `100_000e18` of collateral that is `9467.28e18`. The same inputs with a single final division pay `11281.83174378e18`. LPs are short `1814.55174378e18`. The fixed charge pays that fair amount.

## Background

Sherlock's August 2024 Velar Artha contest, issue H-1, reported by 0xbranded. Borrow and funding fees are built from `utilization`, `scale`, and `apply` in the Vyper math. `DENOM` is `1e9`. `MAX_FEE` of 65 is the annualized cap near 100%. A whole-percent utilization plus an integer rate drops a full step of fee. Positions pay less, so borrow-fee liquidations take longer, and LPs are paid less for the same risk. This reduction uses the report's numbers: interest `1_099_999e18`, reserves `10_000_000e18`, collateral `100_000e18`, and `15_778_800` blocks in a year.

## The vulnerable code

```solidity
util = interest / (reserves / 100); // @> VULN: whole percent only. 10.9999 becomes 10.
rate = (MAX_FEE * s1) / 100;
fee = (COLLATERAL * rate * YEAR_BLOCKS) / DENOM;
```

The audited expressions are `utilization`, `scale`, and `apply` as quoted in the finding. `check_fee` is not quoted. At these inputs `scale` already returns 6, which is the rate the report uses.

## Root cause

Two integer divisions run before the fee is multiplied by the collateral and the number of blocks. The first keeps only a whole percent. The second stores the rate as an integer. Both round down. The fair fee multiplies collateral, max fee, interest, and blocks, then divides once by reserves and `DENOM`.

## Preconditions

- Reserves are `10_000_000e18`. Open interest is `1_099_999e18`.
- `MAX_FEE` is 65. `DENOM` is `1_000_000_000`. The term is `15_778_800` blocks.
- Collateral charged is `100_000e18`.
- Buggy path: utilization 10, rate 6, fee `9467280000000000000000`.
- Fair path: fee `11281831743780000000000`.

## Attack walkthrough

1. `charge` stores utilization 10 and rate 6, then transfers `9467280000000000000000` to the LP receiver.
2. The fair fee on the same inputs is `11281831743780000000000`.
3. The difference, `1814551743780000000000`, is minted to the sink as the unpaid fee.
4. The control uses one final division and pays the fair fee. The LP receiver is not short.

## Diagrams

```mermaid
flowchart TD
    Open["Interest 1099999e18 on reserves 10000000e18"] --> Util["utilization truncates 10.9999 percent to 10"]
    Util --> Rate["scale 65 times 10 over 100 stores rate 6"]
    Rate --> Paid["apply pays 9467.28e18 to LPs"]
    Paid --> Fair["One division pays 11281.83174378e18"]
    Fair --> Gap["LPs are short 1814.55174378e18"]
```

## Impact

LPs earn `9467.28e18` instead of `11281.83174378e18` on this collateral for the year. The unpaid `1814.55174378e18` stays with the position. The same truncation makes borrow-fee liquidations later than the unrounded rate, because the position is charged less than it owes.

## Remediation

Keep more than two digits of utilization, and do not round the rate to an integer before multiplying by collateral and elapsed blocks:

```diff
- util = interest / (reserves / 100);
- rate = (MAX_FEE * util) / 100;
- fee = (collateral * rate * terms) / DENOM;
+ fee = (collateral * MAX_FEE * interest * terms) / (reserves * DENOM);
```

## Fix

**Pay the borrow fee with one final division.** `FeeEngine.charge` multiplies the collateral held by the engine, `MAX_FEE`, open interest and the year, then divides once by reserves and `DENOM`. `util`, `rate`, `s1`, `s2` and `s3` stay in storage and remain 0 on this path. The external interface is unchanged.

```diff
     function charge() external returns (uint256 fee) {
         uint256 reserves = RESERVES;
         uint256 interest = INTEREST;
-        util = interest / (reserves / 100); // @> VULN: whole percent only. 10.9999 becomes 10.
-        s1 = util;
-        rate = (MAX_FEE * s1) / 100;
-        s2 = s1 + rate;
-        fee = (COLLATERAL * rate * YEAR_BLOCKS) / DENOM;
+        fee = (token.balanceOf(address(this)) * MAX_FEE * interest * YEAR_BLOCKS) / (reserves * DENOM); // FIX: one final division
         paid = fee;
-        s3 = s2 + paid;
         token.transfer(lp, fee);
     }
```

**Why it stops the exploit.** `Exploit.run` calls `charge` with the engine holding `100_000e18`, open interest `1_099_999e18` and reserves `10_000_000e18`. The fee is `11281831743780000000000`. `require(fee == BUGGY, "buggy")` reverts because `BUGGY` is `9467280000000000000000`. The revert rolls back the LP transfer and the unpaid-fee mint. The sink holds 0 `UNPAID` and the engine still holds `100_000e18`.

**Provenance.** [Sherlock issue 66](https://github.com/sherlock-audit/2024-08-velar-artha-judging/issues/66) recommends `DENOM = 1_000_000_000_000` and scaling percentages by `100_000`. Its `utilization2` / `scale2` sample still divides to an integer utilization and an integer rate before `apply2`. The sponsor pull request named for the fix, [Velar-co/gl-sherlock#3](https://github.com/Velar-co/gl-sherlock/pull/3), returns 404, so that diff could not be copied. This reduction's `FeeEngineFixed` and the Remediation section already use one final division, `collateral * MAX_FEE * interest * blocks / (reserves * DENOM)`. The patch puts that product in `FeeEngine.charge`. The multiplied balance is the seeded collateral, `100_000e18`, and the fee is `11281831743780000000000`, the same value `FeeEngineFixed` pays. `FeeEngineFixed` is left as the control.

**Verified with Foundry.** The patched copy is [patch/src/test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss.sol](patch/src/test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss.sol). [test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss_patch.sol](test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss_patch.sol) runs the same `Exploit` against it.

```bash
cd 41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrow_fee_underpays_lps` (control, original code) | PASS: buggy fee `9467280000000000000000`, fair fee `11281831743780000000000`, shortfall `1814551743780000000000` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy`; sink `UNPAID` is 0; the LP transfer is undone; the engine keeps `100_000e18` |
| `test_patched_chargePaysTheFairFee` (honest charge) | PASS: fee `11281831743780000000000`, matching `FeeEngineFixed`; the engine keeps `88718168256220000000000` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed engine. "Go to the fix" stops on the single division that pays `11281831743780000000000`.

## How to reproduce

```bash
cd 41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss_exp
forge test -vv
```

## Sources

- AuditVault finding: [41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss](https://github.com/Auditware/AuditVault/blob/main/findings/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss.md)
- Sherlock, Velar Artha, August 2024: https://github.com/sherlock-audit/2024-08-velar-artha-judging/issues/66
