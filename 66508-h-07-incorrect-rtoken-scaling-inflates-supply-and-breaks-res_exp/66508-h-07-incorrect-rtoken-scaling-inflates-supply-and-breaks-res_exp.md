# Regnum RToken applies the liquidity index twice and reports 157.5

> **Vulnerability classes:** vuln/arithmetic/index-scaling · vuln/defi/supply-accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | `totalSupply` reports 157.5. One application of the 1.05 index reports 154.999... The gap is 2.5 ether plus 1 wei. The report's unrounded total is 155 |
| **Vulnerable contract** | `RToken.totalSupply` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | A new deposit is added to the raw total and the raw total is then multiplied by the liquidity index |

```mermaid
flowchart TD
    A["Deposit 100 at index 1, then the index becomes 1.05"] --> B["Deposit 50 and add it raw"]
    B --> C["VULN totalSupply multiplies raw 150 by 1.05"]
    C --> D["The reported supply is 157.5"]
    B --> E["Control divides the new 50 by the index before adding it"]
    E --> F["The reported supply is 154.999..."]
```

## TL;DR

The published example deposits 100 while `liquidityIndex` is 1. The index grows to 1.05, so that deposit reads 105. A second deposit of 50 is added straight onto the raw total, which is now 150. `totalSupply` multiplies by the index again: `150 * 1.05 = 157.5`.

The report's unrounded honest total is `(100 * 1.05) + 50 = 155`. Integer scaling divides the new 50 by 1.05 before storing it and then multiplies once, which is `154.999...` wei short of 155 because `1.05 ether` does not divide `50 ether` evenly. The quoted path is `2.5 ether + 1 wei` above that scaled total.

## The vulnerable code

```solidity
function deposit(uint256 amount) external {
    raw += amount;
}

function totalSupply() public returns (uint256 supply) {
    supply = raw * idx / 1 ether; // @> VULN: the second deposit is multiplied by the index a second time
}
```

## Impact

Reserve and utilization math that reads this supply sees 157.5 where one pass of the index is 154.999... The second deposit of 50 is scaled a second time as soon as it is added.

## Fix

**Store each deposit as scaled principal so totalSupply applies the index once.** `deposit()`
divides the amount by the current `index` before adding it to the stored total, and
`totalSupply()` keeps multiplying by the index once. Only that line changes (plus the comment on
the `totalSupply()` line); storage layout and the interface are unchanged. This is the change
Regnum shipped for H-07, as quoted in a later Pashov review of the same code
([Regnum Aurum review, 2025-11-27, L-03](https://github.com/pashov/audits/blob/master/team/md/Regnum%20Aurum-security-review_2025-11-27.md)).

```diff
     function deposit(uint256 amount) external {
-        raw += amount;
+        raw += amount * 1 ether / index; // FIX: store scaled principal (amount divided by the current index)
         lastRaw = raw;
         deposits += 1;
     }
 
     function totalSupply() public returns (uint256 supply) {
         uint256 idx = index;
-        supply = raw * idx / 1 ether; // @> VULN: the second deposit is multiplied by the index a second time
+        supply = raw * idx / 1 ether; // the index is applied once, to scaled principal
         lastSupply = supply;
     }
```

**Why it stops the exploit.** The second deposit of 50 arrives at index 1.05 and is now stored as
`50 / 1.05 = 47.619...` of principal, so the stored total is 147.619... instead of 150.
`totalSupply()` returns `154999999999999999999` (one pass of the index) instead of 157.5. The
exploit's own `require(reported == 157.5 ether, "reports 157.5")` fails, the run reverts, and
nothing is minted to the over-supply probe.

**Provenance.** Pashov's recommendation for H-07 (marked Resolved) is to store
`amount.rayDiv(liquidityIndex)` on mint and burn and to apply the index only inside
`totalSupply()`. Regnum's repository is private; the later review quotes the shipped
`RToken.mint` as `_rawTotalDeposits += amount.rayDiv(index)` and `burn` as subtracting
`amount.rayDiv(index)`. The model has no burn, so the deposit line is the whole change. It uses
`1 ether` fixed point and rounds down, like the model's `RTokenFixed`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res.sol](patch/src/test/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res.sol);
[test/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res_patch.sol](test/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res_patch.sol)
runs the same `Exploit` against it.

```bash
forge test -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_deposit_is_scaled_twice` (control, original code) | PASS: supply 157.5 ether, `2500000000000000001` minted to the probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `reports 157.5`, nothing minted; the same deposits report `154999999999999999999` |
| `test_patched_supplyTracksScaledDeposits` (functionality) | PASS: 100 at index 1 reads 100, then 105 at 1.05; after +50 the supply is 155 within 1 wei and equals `RTokenFixed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `RToken`. "Go to the fix" stops on the second deposit, where 50 is
divided by the index before it is stored.

## How to reproduce

```bash
cd 66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res_exp
forge test -vv
```

`test_exploit_second_deposit_is_scaled_twice` asserts 157.5 ether. `test_control_scales_the_deposit_once` asserts `154999999999999999999`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66508-h-07-incorrect-rtoken-scaling-inflates-supply-and-breaks-res.md
- Pashov report: Regnum Aurum security review, 2025-06-26
