# Ammplify — H-5: Borrow fee uses APY as per-second rate (extreme overcharge)

> **Vulnerability classes:** fee-calculation · wrong-state · fee-accounting · timestamp-dependence

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o_exp.sol](test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `sector/lending` · `platform/sherlock` · `fee-calculation` · `wrong-state` · `fee-accounting` · `integer-bounds` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — borrowers overcharged ~31,536,000× (APY treated as per-second) |
| **Protocol** | Ammplify (itos-finance) |
| **Vulnerable code** | `FeeWalker.chargeTrueFeeRate` multiplies annual rate by `timeDiff` without `/ 365 days` |
| **Bug class** | Unit mismatch (annual rate × seconds) |
| **Finding** | Sherlock 2025-09-ammplify · #63171 / issue 379 · reporters ARMoh, SOPROBRO, blockace |
| **Report** | [sherlock-audit/2025-09-ammplify-judging](https://github.com/sherlock-audit/2025-09-ammplify-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.md) |
| **Status** | Audit finding — fixed in itos-finance/Ammplify PR #40. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Smooth rate curve returns an **annual** rate (APY) in Q64.64.
2. `chargeTrueFeeRate` does `takerRateX64 = timeDiff * calculateRateX64(util)` with no `/ 365 days`.
3. Even 1 second of borrow accrues ~22% of principal at the PoC rate; intended fee is dust.
4. Closing a taker position drains collateral via catastrophic fees.

---

## The vulnerable code

```solidity
uint256 timeDiff = uint128(block.timestamp) - data.timestamp;
uint256 takerRateX64 = timeDiff * data.fees.rateConfig.calculateRateX64(
    uint64((totalTLiq << 64) / totalMLiq)
); // @> VULN: APY used as per-second — missing / 365 days
// FIX: FullMath.mulDiv(timeDiff, calculateRateX64(...), 365 days)
```

---

## Root cause

Annual rate applied as if it were already a per-second rate. Library docs (`SmoothRateCurveLib`) define SPR = APR / 31_536_000; the walker never applies that conversion.

## Preconditions

- Non-zero taker liquidity / borrow so fees are charged.
- Any positive elapsed time between open and charge (even 1 second).

## Attack walkthrough

1. Open borrow with 50e18 principal at ~50% util.
2. `chargeTrueFeeRate` multiplies APY by elapsed seconds.
3. Fee = principal × inflated rate ≫ annualized intent.
4. Borrower pays orders-of-magnitude more than designed.

## Diagrams

```mermaid
flowchart TD
    A["calculateRateX64 returns APY"] --> B["timeDiff * APY"]
    B --> C["takerRateX64 inflated ~31.5M x"]
    C --> D["Fee = principal * rate"]
    D --> E["Borrower overcharged / collateral drained"]
    F["FIX: mulDiv timeDiff APY 365 days"] -.-> B
```

## Impact

Catastrophic borrower overcharging for any non-zero hold time; potential total loss of collateral on brief borrows.

## Fix

**Make the fee curve return a per-second rate (SPR) instead of an annual one.** In the PoC the
fee curve is the `RateConfig` stub. Its `calculateRateX64` now returns the annual rate divided by
`365 days`, the per-second unit that `chargeTrueFeeRate`'s `timeDiff * rate` expects. The walker
formula is unchanged. So are the storage layout and the interface. This is the fix Ammplify
shipped in PR #40 ([merge commit ed5a3ce](https://github.com/itos-finance/AmmplifyPublic/commit/ed5a3ce5719a49c13dcc82057c8686c511151f61),
branch `379-UseSPRDefaultFeeCurve`). That commit re-encodes the default fee curve in `FeeLib.init`
as an SPR ("Target 20% APR at 70% util ... Stored as SPR").

```diff
     function calculateRateX64(uint64 /*utilX64*/) external pure returns (uint256) {
-        return ANNUAL_RATE_X64;
+        return ANNUAL_RATE_X64 / 365 days; // FIX: the curve returns a per-second rate (SPR = APR / 31_536_000)
     }
...
         uint256 takerRateX64 = timeDiff * rateConfig.calculateRateX64(
             uint64((totalTLiq << 64) / totalMLiq)
-        ); // @> VULN: APY used as per-second rate — missing / 365 days; fees inflated ~31_536_000×
+        ); // FIX: rate is per-second now (see RateConfig), so timeDiff * rate is the correct accrual
...
     function correctFeeX(uint256 timeDiff) external view returns (uint256) {
-        uint256 annual = rateConfig.calculateRateX64(0);
+        uint256 annual = rateConfig.ANNUAL_RATE_X64(); // the curve now returns SPR; read the annual rate itself
         uint256 correctRate = (timeDiff * annual) / 365 days;
```

The `correctFeeX` change only affects the PoC's reference calculation. It must still start from
the annual rate, not from the curve's new per-second output. The other changed lines in
[patch/fix.diff](patch/fix.diff) are comments that would otherwise still call the walker line
vulnerable.

**Why it stops the exploit.** The overcharge comes from multiplying an annual rate by elapsed
seconds. With the curve returning `4216398645419327111 / 365 days = 133701123966` (Q64.64, about
7.2e-9 per second), one second on the 50e18 borrow costs 362397622669 wei (3.6e-7 COL). Before the
fix it cost 11.43e18, 22.86% of the principal. That is the same amount `correctFeeX(1)` computes,
so the run's `require(feePaid > correctFee)` fails. `run()` reverts with `must overcharge vs
annualized`, and the charge is rolled back. Fees still accrue at the intended rate: a borrow held
for 365 days pays 11.428571428496753920e18. That is principal × APR, minus a 6.5e-12 relative
rounding loss from the per-second division.

**Provenance.** The protocol's own fix: Ammplify PR #40, merge commit `ed5a3ce` in the public
mirror `itos-finance/AmmplifyPublic` (the PR link in Sherlock's judging thread points to the
private `itos-finance/Ammplify`). The commit changes only the default curve's parameters, so
`calculateRateX64` returns an SPR, as the `SmoothRateCurveLib` comments define it ("SPR factor
31536000"). It leaves `takerRateX64 = timeDiff * calculateRateX64(...)` in `chargeTrueFeeRate` as
it was. The audit recommended dividing by `365 days` in the walker with `FullMath.mulDiv`. That
is equivalent, but it is not what shipped. The `FIX:` comment in the vulnerable-code snippet above
describes that recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.sol](patch/src/test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.sol).
[test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o_patch.sol](test/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_apyUsedAsPerSecondOvercharges` (control, original code) | PASS: 1 second costs 11.43e18 COL on a 50e18 borrow |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `must overcharge vs annualized`; sink gets 0 COL. The same 1-second charge outside the run costs 362397622669 wei, equal to `correctFeeX(1)` |
| `test_patched_oneYearBorrowPaysAnnualRate` (functionality) | PASS: 365 days cost 11.428571428496753920e18 against principal × APR of 11.428571428571431356e18; the sink receives exactly that and the accrual clock advances |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed curve. "Go to the fix" stops on `takerRateX64 = timeDiff * rate`, which
now multiplies 1 second by the per-second rate.

## Sources

- [AuditVault finding #63171](https://github.com/Auditware/AuditVault/blob/main/findings/63171-h-5-borrow-fee-uses-apy-as-per-second-rate-causing-extreme-o.md)
- [Sherlock 2025-09-ammplify judging #379](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/379)
- Reduced source: sherlock-audit/2025-09-ammplify — `src/walkers/Fee.sol` `chargeTrueFeeRate` (fix: itos-finance/Ammplify PR #40)
