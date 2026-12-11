# GTE — swap drains pair via phantom amountIn from launchpad fees

> **Vulnerability classes:** fee-calculation · direct-drain · fee-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using_exp.sol](test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `fee-calculation` · `direct-drain` · `fee-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — free token out up to ~accrued fees per swap; repeatable |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `GTELaunchpadV2Pair.swap` amountIn inference |
| **Bug class** | Balance/reserve mismatch with fees |
| **Finding** | Code4rena 2025-08 GTE · #64852 · H-04 · Nyxaris |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Reserves exclude accrued launchpad fees; balances include them.
2. `amountIn` is inferred as `balance - (reserve - amountOut)`.
3. Taking `amountOut ≈ fee` with no transfer credits a phantom amountIn.
4. K still holds (fee-inflated balances); attacker drains without paying.

---

## The vulnerable code

```solidity
uint256 amount0In = balance0 > _reserve0 - amount0Out ? balance0 - (_reserve0 - amount0Out) : 0; // @> VULN
uint256 amount1In = balance1 > _reserve1 - amount1Out ? balance1 - (_reserve1 - amount1Out) : 0; // @> VULN
```

**Fix:** subtract accrued launchpad fees when measuring amountIn and when checking K.

---

## Root cause

amountIn math treats fee inventory as if the attacker deposited it.

---

## Preconditions

- Non-zero accrued launchpad fees; same-block so fees not distributed.

---

## Attack walkthrough

1. Seed pair with reserves + fee0.
2. Call `swap(amount0Out ≈ fee0 * 997/1000, 0, attacker)` with no input transfer.
3. Pair credits phantom amount0In and pays out tokens.

---

## Diagrams

```mermaid
sequenceDiagram
  participant A as Attacker
  participant P as GTELaunchpadV2Pair
  A->>P: swap amountOut approx fee no input
  Note over P: amountIn inferred from fee balance
  P->>A: amountOut tokens drained
```

---

## Impact

Theft of pair inventory up to fee residual, repeatable same-block.

---

## Fix

**Take the accrued launchpad fees out of the balances before inferring amountIn and checking K.**
`swap()` now reads `balance0`/`balance1` net of `accruedLaunchpadFee0`/`accruedLaunchpadFee1`,
the same basis as the reserves. Since those balances already exclude the fees, the reserve
update stores them directly instead of subtracting the fees a second time. Storage layout and
the external interface are unchanged; the other edited lines are comments.

```diff
             if (amount0Out > 0) _safeTransfer(_token0, to, amount0Out);
             if (amount1Out > 0) _safeTransfer(_token1, to, amount1Out);
-            balance0 = MockERC20(_token0).balanceOf(address(this));
-            balance1 = MockERC20(_token1).balanceOf(address(this));
+            balance0 = MockERC20(_token0).balanceOf(address(this)) - accruedLaunchpadFee0; // FIX: fees are not liquidity
+            balance1 = MockERC20(_token1).balanceOf(address(this)) - accruedLaunchpadFee1; // FIX: fees are not liquidity
         }
-        // @> VULN: balance includes accrued fees; reserve excludes them → phantom amountIn
+        // balance now excludes accrued fees, like the reserve → no phantom amountIn
         uint256 amount0In = balance0 > _reserve0 - amount0Out ? balance0 - (_reserve0 - amount0Out) : 0;
-        // @> VULN: same phantom amountIn on token1 side
+        // same on the token1 side
         uint256 amount1In = balance1 > _reserve1 - amount1Out ? balance1 - (_reserve1 - amount1Out) : 0;
         // FIX: use (balance - accruedFee) when inferring amountIn
         require(amount0In > 0 || amount1In > 0, "INSUFFICIENT_INPUT_AMOUNT");
 
         {
-            // K check — balances inflated by fees so free drain can still pass with small haircut
+            // K check on fee-exclusive balances (FIX: accrued fees no longer inflate it)
             uint256 balance0Adjusted = balance0 * 1000 - amount0In * 3;
             uint256 balance1Adjusted = balance1 * 1000 - amount1In * 3;
 ...
             // same-block: fees remain accrued
-            reserve0 = uint112(balance0) - accruedLaunchpadFee0;
-            reserve1 = uint112(balance1) - accruedLaunchpadFee1;
+            reserve0 = uint112(balance0); // FIX: balance0 already excludes accruedLaunchpadFee0
+            reserve1 = uint112(balance1); // FIX: balance1 already excludes accruedLaunchpadFee1
         }
```

**Why it stops the exploit.** The attack asks for 49,850 BASE out and sends nothing in. After
the payout the pair holds 1,000,150 BASE, 50,000 of which are accrued fees. The vulnerable code
compared that full balance with `reserve0 - amount0Out` = 950,150 and credited a phantom
`amount0In` of 50,000, which also let the K check pass. The patched code measures
1,000,150 - 50,000 = 950,150, so `amount0In` is 0 and `swap()` reverts with
`INSUFFICIENT_INPUT_AMOUNT`. The exploit keeps 0 BASE (49,850 BASE on the original code), and the
pair keeps its 1,000,000 BASE reserve plus the 50,000 BASE owed to the fee distributor.

**Provenance.** This is the Code4rena H-04 recommendation
([report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad)): subtract the accrued
launchpad fees when inferring the amounts sent in and before the K check. No sponsor fix
commit is public (the report links none and the findings repository is not public), so the
patch implements the recommendation in this PoC's reduced pair. In the real
`GTELaunchpadV2Pair` the reserve update happens in `_update()`, which subtracts the accrued
plus newly earned fees from the balance it receives; the reduced pair here writes the reserves
inline and has no new-fee accrual, so storing the fee-exclusive balance is the equivalent.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.sol](patch/src/test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.sol);
[test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using_patch.sol](test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 49,850 BASE drained with nothing sent in |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_INPUT_AMOUNT`; on a seeded pair the same free swap (and a 1-wei one) reverts, reserves stay 1,000,000/1,000,000 and the 50,000 BASE of fees stay accrued |
| `test_patched_honestSwapStillWorks` (functionality) | PASS: 1,000 QUOTE in returns the Uniswap V2 quote of 996.006981 BASE, reserves move by exactly in/out, fees untouched; asking for more fails the K check |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pair. "Go to the fix" stops on the balance read that now leaves
out the accrued fees.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/uniswap/GTELaunchpadV2Pair.sol#L250-L251
