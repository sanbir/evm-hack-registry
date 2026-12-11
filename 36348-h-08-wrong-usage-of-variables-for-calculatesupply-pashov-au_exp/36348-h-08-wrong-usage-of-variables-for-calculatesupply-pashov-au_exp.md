# Lucidly — addLiquidity solves supply with the wrong balances

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au_exp.sol](test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the first add on an empty pool reverts, and a later add of 100 and 100 mints **200.000000000000020218 LP** instead of **179.999999999999942197 LP** |
| **Protocol** | Lucidly `Pool.addLiquidity` |
| **Vulnerable code** | The first `_calculateSupply` call passes `_prevSupply`, the final virtual balances, and `true` |
| **Bug class** | Wrong arguments to the supply update |
| **Finding** | Pashov Audit Group — Lucidly, H-08 · id 36348 |
| **Report** | [Lucidly security review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.md) |
| **Status** | The second call in the function is the correct one. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`addLiquidity` calls `_calculateSupply` with `_prevSupply`, `_virtualBalanceProdFinal`, `_virtualBalanceSumFinal`, and `true`. The supply argument should be the running supply, the balances should be the fee-adjusted ones, and the round-up flag should be `_prevSupply == 0`.

On an empty pool `_prevSupply` is 0. `_calculateSupply` reverts on that zero, so the first add mints **0** LP.

After a seed of 100 and 100, supply is **200.000000000000020000 LP**. Adding another 100 and 100 should mint **179.999999999999942197 LP** once the 10 percent fee is removed from the credited balances. The buggy call mints **200.000000000000020218 LP**. The excess is **20.000000000000078021 LP**. A full withdrawal of that LP quotes **100.000000000000000054** of token0. The fair withdrawal quotes **94.736842105263136896**.

`run()` does not warp. Weights are equal and rates are 1, so the product of a balanced pool is 1. Amplification is `100e18`.

## The vulnerable code

```solidity
// @> VULN: _prevSupply, the final balances, and true — not the fee-adjusted supply
(nextSupply, prodFinal) = _calculateSupply(2, prevSupply, AMPLIFICATION, prodFinal, sumFinal, true);
```

`_calculateSupply` starts with `require(supply_ != 0)`, which is the zero check the report points at. The fixed call passes `prevSupply == 0 ? sum : prevSupply` and `prevSupply == 0` as the round-up flag, and it uses the balances after the fee.

## Root cause

The first call was written with the arguments of the later fee mint: previous supply, final balances, and round up. Those are the wrong inputs for the LP minted to the depositor. The zero previous supply also makes the first deposit revert.

## Preconditions

- Two assets, equal weights, rate 1, amplification `100e18`, fee 10 percent.
- The empty-pool add is attempted before any seed.
- The mis-mint is measured after a seed of **100** and **100**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. `addLiquidity(100, 100)` on the empty pool. `_prevSupply` is 0. The call reverts. Minted LP is **0**.
2. Seed **100** and **100**. Supply becomes **200.000000000000020000 LP**, minted to the genesis LP.
3. `previewFair(100, 100)` returns **179.999999999999942197 LP**.
4. The buggy `addLiquidity(100, 100)` mints **200.000000000000020218 LP** to the depositor.
5. `quoteWithdraw` of that LP returns **100.000000000000000054** of token0, against a fair quote of **94.736842105263136896**.

Control: the fixed pool's first `addLiquidity(100, 100)` mints a non-zero supply. A second add mints strictly less than **200 LP**, because the 10 percent fee is not given to the depositor.

## Diagrams

```mermaid
flowchart TD
  A["Empty pool: prevSupply is 0"] --> B["addLiquidity reverts inside the zero check"]
  B --> C["Seed of 100 and 100 mints 200.000000000000020000 LP"]
  C --> D["Fair mint of the next 100 and 100 is 179.999999999999942197 LP"]
  D --> E["Buggy call uses the final balances and rounds up"]
  E --> F["Depositor receives 200.000000000000020218 LP"]
  F --> G["Excess is 20.000000000000078021 LP"]
```

## Impact

The pool cannot take its first deposit through `addLiquidity`. After it has supply, a depositor of **100** and **100** is minted **20.000000000000078021 LP** more than the fee-adjusted mint, and a withdrawal of that LP returns the deposit without leaving the **10 percent** fee in the pool.

## Remediation

Pass the running supply, the fee-adjusted product and sum, and `_prevSupply == 0` into the first `_calculateSupply`. That is the call the report says is already correct on the second use.

## Fix

**Solve the minted supply from the running supply and the fee-adjusted balances.** The supply
call in `addLiquidity` now starts from `prevSupply == 0 ? sum : prevSupply`, is given the balances
after the 10 percent fee, and rounds up only when `prevSupply == 0`. Nothing else changes: the
storage layout, the interface, `seed`, `previewFair`, `PoolFixed` and the `Exploit` are as before,
and every line below the function keeps its number.

```diff
     function addLiquidity(uint256 a0, uint256 a1, address receiver) external virtual returns (uint256 minted) {
         uint256 prevSupply = supply;
+        uint256 c0 = b0 + a0 - (a0 * FEE_BPS / 10_000); // FIX: fee-adjusted balances
+        uint256 c1 = b1 + a1 - (a1 * FEE_BPS / 10_000);
         b0 += a0;
         b1 += a1;
-        uint256 sumFinal = b0 + b1;
-        uint256 prodFinal = _prod(b0, b1, sumFinal);
-        uint256 nextSupply;
-        (nextSupply, prodFinal) = _calculateSupply(2, prevSupply, AMPLIFICATION, prodFinal, sumFinal, true);
+        uint256 sum = c0 + c1;
+        uint256 prod = _prod(c0, c1, sum);
+        (uint256 nextSupply,) = _calculateSupply(2, prevSupply == 0 ? sum : prevSupply, AMPLIFICATION, prod, sum, prevSupply == 0); // FIX
         supply = nextSupply;
         minted = nextSupply - prevSupply;
-        // @> VULN: mint uses supply solved from prevSupply and the final balances
         lp.mint(receiver, minted);
     }
```

**Why it stops the exploit.** Both halves of the bug go away. On the empty pool the solve starts
from the fee-adjusted sum 90 + 90 instead of a zero supply, so the first `addLiquidity(100, 100)`
mints **180.000000000000018000 LP** instead of reverting. The run assumed that add fails and next
calls `seed`, which now reverts with `seeded` because the pool already has supply; the whole run
is rolled back and the depositor holds 0 LP. On the state the run would have built (seed 100 and
100, supply 200.000000000000020000 LP), the fixed `addLiquidity(100, 100)` mints
**179.999999999999942197 LP**, exactly `previewFair`, instead of 200.000000000000020218 LP. The
20.000000000000078021 LP excess is gone and a full withdrawal quotes 94.736842105263136896 of
token0, not 100.000000000000000054.

**Provenance.** Pashov H-08 asks for the first `_calculateSupply` call to use `_supply`,
`_virtualBalanceProd`, `_virtualBalanceSum` and `_prevSupply == 0`. Lucidly shipped it: the
[first review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)
lists fixes commit `f36389e`, and the
[follow-up review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review-June.md)
quotes the later `addLiquidity` calling
`_calculateSupply(_numTokens, _supply, amplification, _virtualBalanceProd, _virtualBalanceSum, _prevSupply == 0)`.
The `lucidly-core-v1` repository is no longer public, so the shipped code is taken from that quote.
In this model the fee-adjusted balances are the pool balances plus the deposit minus the fee, the
empty-pool start value is the balance sum, and the separate fee mint to the staking address (the
real pool's second call, with the final balances) is not modelled.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.sol](patch/src/test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.sol);
[test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au_patch.sol](test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_mints_the_pre_fee_supply` (control, original code) | PASS: first add mints 0, buggy mint 200.000000000000020218 LP against a fair 179.999999999999942197 LP |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `seeded`, 0 LP minted; on the seeded state the add mints 179.999999999999942197 LP and the withdrawal quote is 94.736842105263136896 |
| `test_patched_firstAddMintsOnEmptyPool` (functionality) | PASS: first add on an empty pool mints 180.000000000000018000 LP; a second add mints exactly `previewFair`, 199.999999999999944218 LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the corrected `_calculateSupply` call,
which now passes on the empty pool.

## Sources

- [AuditVault finding 36348](https://github.com/Auditware/AuditVault/blob/main/findings/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.md)
- [Pashov Lucidly security review, H-08](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)
- Audited tree: [lucidlyfi/lucidly-core-v1 Pool.sol](https://github.com/lucidlyfi/lucidly-core-v1/blob/f00c45bbadc836b9eaa94717a0b3aa017e792588/src/Pool.sol#L520)

### Taxonomy

- `severity/high`
- `vuln/logic/wrong-condition`
- `vuln/logic/state-update`
