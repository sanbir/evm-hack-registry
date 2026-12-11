# GTE — burn over-estimates LP distribution when launchpad fees accrued

> **Vulnerability classes:** fee-calculation · direct-drain · fee-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou_exp.sol](test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `fee-calculation` · `direct-drain` · `fee-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — LP burn claims a share of accrued launchpad fees; repeatable drain |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `GTELaunchpadV2Pair.burn` amounts from balances |
| **Bug class** | Fee-inclusive pro-rata on burn |
| **Finding** | Code4rena 2025-08 GTE · #64851 · H-03 · AvantGard |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Accrued launchpad fees sit in pair balances but are excluded from reserves.
2. `mint` prices LP against reserves; `burn` pays out against full balances.
3. Mint + burn captures a slice of fees that belong to the distributor.
4. HARM: positive token0 profit stolen from fee accrual (~9.09e21 units in the synthetic).

---

## The vulnerable code

```solidity
amount0 = liquidity.mul(balance0) / _totalSupply; // @> VULN
amount1 = liquidity.mul(balance1) / _totalSupply; // @> VULN
```

**Fix:** subtract `accruedLaunchpadFee{0,1}` from balances before pro-rata.

---

## Root cause

Reserves = balances − accrued launchpad fees. Burn ignores that split and treats fee inventory as LP-claimable.

---

## Preconditions

- Non-zero `accruedLaunchpadFee0` or `accruedLaunchpadFee1` (prior swaps, same block so fees not yet distributed).
- Attacker can mint and burn LP.

---

## Attack walkthrough

1. Seed pool with liquidity and token0 fee accrual.
2. Deposit proportional amounts; mint LP.
3. Transfer LP to pair and burn.
4. Receive more token0 than deposited — the fee over-claim.

---

## Diagrams

```mermaid
flowchart TD
  A["Swaps accrue launchpad fees"] --> B["balances = reserves + fees"]
  B --> C["Attacker mints LP vs reserves"]
  C --> D["Attacker burns LP vs balances"]
  D --> E["Profit = fee share stolen"]
```

---

## Impact

Direct drain of launchpad fee inventory; repeatable same-block until fees are cleared.

---

## Fix

**Deduct accrued launchpad fees from the balances burn() pays out of.** The two pro-rata lines
in `GTELaunchpadV2Pair.burn()` now use `balance0 - accruedLaunchpadFee0` and
`balance1 - accruedLaunchpadFee1` instead of the raw balances. Nothing else changes: `mint()`,
the reserve update, the storage layout and the interface are as before.

```diff
         uint256 _totalSupply = totalSupply; // gas savings, must be defined here since totalSupply can update in _mintFee
-        // @> VULN: pro-rata uses full balances including accrued launchpad fees owed to distributor
-        amount0 = liquidity * balance0 / _totalSupply; // using balances ensures pro-rata distribution
-        // @> VULN: same fee inclusion on token1
-        amount1 = liquidity * balance1 / _totalSupply; // using balances ensures pro-rata distribution
-        // FIX: amount0 = liquidity * (balance0 - accruedLaunchpadFee0) / _totalSupply;
-        // FIX: amount1 = liquidity * (balance1 - accruedLaunchpadFee1) / _totalSupply;
+        // FIX: pro-rata uses balances minus the accrued launchpad fees owed to the distributor
+        amount0 = liquidity * (balance0 - accruedLaunchpadFee0) / _totalSupply; // FIX: fees are not LP-claimable
+        // FIX: same fee exclusion on token1
+        amount1 = liquidity * (balance1 - accruedLaunchpadFee1) / _totalSupply; // FIX: fees are not LP-claimable
+        // The accrued fees stay in the pair for the distributor; LPs redeem against
+        // balances - fees, the same base (the reserves) that mint() prices against.
         require(amount0 > 0 && amount1 > 0, "INSUFFICIENT_LIQUIDITY_BURNED");
```

**Why it stops the exploit.** The attack mints 100,000 LP against the fee-free reserves
(1,000,000 / 1,000,000) and burns them against a token0 balance of 1,200,000 that still holds
100,000 of accrued launchpad fees. On the original code the burn pays
100,000 × 1,200,000 / 1,100,000 ≈ 109,091 token0, a gain of 9,090.9 token0 (9.09e21 wei) taken
from the distributor's fees. With the fix it pays 100,000 × 1,100,000 / 1,100,000 = 100,000 token0,
exactly the deposit. The run's own check `require(out0 > dep0)` then reverts with
`harm not demonstrated: burn did not over-pay token0`, the whole run is rolled back, and in the
same steps without that check the 100,000 token0 of fees stay in the pair.

**Provenance.** This is the recommended mitigation of Code4rena 2025-08 GTE H-03 (AvantGard,
[report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad)): subtract
`accruedLaunchpadFee0/1` from `balance0/1` in the two pro-rata lines of `burn()`. The published
report shows no sponsor fix commit or mitigation review for this finding. The patch uses checked
Solidity 0.8 arithmetic where the original uses SafeMath `.mul`; the subtraction cannot underflow
because the reserves are `balance - accruedLaunchpadFee`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.sol](patch/src/test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.sol);
[test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou_patch.sol](test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: burn returns ≈109,091 token0 for a 100,000 deposit; 9.09e21 wei of fees stolen |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: burn did not over-pay token0`; no profit, no LP minted |
| `test_patched_mintBurnRoundTripLeavesFees` (functionality) | PASS: mint then burn returns exactly 100,000 / 100,000; the pair keeps 1,000,000 reserve + 100,000 accrued fee token0 |
| `test_patched_honestLpRedeemsReserveShare` (functionality) | PASS: the seed LP redeems its full pro-rata share of the 1,000,000 reserves; only the fees and the locked minimum liquidity stay |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pair. "Go to the fix" stops on the `amount0` line in `burn()` that
now leaves the accrued fees out of the payout.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/uniswap/GTELaunchpadV2Pair.sol#L217-L218
