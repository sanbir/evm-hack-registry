# GTE — free LP mint when accrued launchpad fees are non-zero

> **Vulnerability classes:** fee-calculation · direct-drain · fee-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w_exp.sol](test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `fee-calculation` · `direct-drain` · `fee-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — free LP then burn drains pair assets |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `GTELaunchpadV2Pair.mint` amount0/1 = balance − reserve |
| **Bug class** | Fee-inclusive deposit measurement |
| **Finding** | Code4rena 2025-08 GTE · #64853 · H-05 · AvantGard |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Reserves = balances − fees.
2. `mint` without transfer sees amount = fees → free LP.
3. Burn cashes out the free share of pool assets.
4. HARM: both tokens stolen with zero deposit.

---

## The vulnerable code

```solidity
uint256 amount0 = balance0.sub(_reserve0); // @> VULN
uint256 amount1 = balance1.sub(_reserve1); // @> VULN
```

**Fix:** subtract accrued launchpad fees from the measured amounts.

---

## Root cause

Deposit delta equals fee residual when the caller transferred nothing.

---

## Preconditions

- Non-zero fees on both sides (or enough on one side after min with the other).
- Same-block fee retention.

---

## Attack walkthrough

1. Seed pool with fees on both tokens.
2. Call `mint` with no pre-transfer → free LP.
3. Burn free LP → extract tokens.

---

## Diagrams

```mermaid
flowchart LR
  F["Accrued fees"] --> M["mint with no transfer"]
  M --> L["Free LP minted"]
  L --> B["burn"]
  B --> S["Stolen tokens"]
```

---

## Impact

Drain of pair liquidity proportional to free LP minted; repeatable same-block.

---

## Fix

**Exclude accrued launchpad fees from the deposit that mint() measures.** `mint()` now computes
each deposit as `balance - reserve - accruedLaunchpadFee`. Only these two lines change; storage
layout, the other functions and the external interface are as before.

```diff
         (uint112 _reserve0, uint112 _reserve1,) = getReserves(); // gas savings
         uint256 balance0 = MockERC20(token0).balanceOf(address(this));
         uint256 balance1 = MockERC20(token1).balanceOf(address(this));
-        // @> VULN: amount includes accrued fees when caller transferred nothing
-        uint256 amount0 = balance0 - _reserve0;
-        // @> VULN: same on token1
-        uint256 amount1 = balance1 - _reserve1;
+        // FIX: the accrued fees sit in the balance but not in the reserve; exclude them
+        uint256 amount0 = balance0 - _reserve0 - accruedLaunchpadFee0;
+        // FIX: same on token1
+        uint256 amount1 = balance1 - _reserve1 - accruedLaunchpadFee1;
```

**Why it stops the exploit.** The pair stores its reserves as balance minus accrued fees, so
`balance - reserve` already equals the fees before anyone sends a token. The attack calls
`mint()` with no transfer: the pair holds 1,050,000 of each token, the reserves are 1,000,000
and the fees 50,000, so the deposit is now measured as 1,050,000 - 1,000,000 - 50,000 = 0
instead of 50,000. `liquidity` is 0 and `mint()` reverts with `INSUFFICIENT_LIQUIDITY_MINTED`,
which rolls back the whole `run()`: no free LP is minted and no BASE or QUOTE is taken (the
vulnerable run mints 5e22 LP and burns it for 50,000 of each token). An honest deposit is still
priced on what was actually sent in.

**Provenance.** This is the Recommended Mitigation of Code4rena 2025-08 GTE H-05
([report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad)): subtract
`accruedLaunchpadFee0`/`accruedLaunchpadFee1` from `balance - reserve` in `mint()`. The
published report shows no sponsor response or fix PR for this finding, so the recommendation is
applied as written, in the PoC's plain-arithmetic form (the original contract uses SafeMath
`.sub`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.sol](patch/src/test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.sol);
[test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w_patch.sol](test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 5e22 LP minted for nothing, burned for 50,000 BASE and 50,000 QUOTE |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_LIQUIDITY_MINTED`; no free LP, nothing stolen |
| `test_patched_zeroDepositMintReverts` (attack step on a seeded pool) | PASS: the no-transfer mint reverts; pool balances, LP supply and accrued fees unchanged |
| `test_patched_depositMintsProportionalLP` (functionality) | PASS: 100,000 of each token into 1,000,000 reserves mints exactly 10% of the supply; fees untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pair. "Go to the fix" stops on the corrected `amount0` line, where
the attacker's deposit now comes out as 0.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/uniswap/GTELaunchpadV2Pair.sol#L187-L188
