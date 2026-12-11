# Burve — DoS on `mint()` and `burn()` due to overestimation of available liquidity

> **Vulnerability classes:** dos-resistance · rounding-direction · fee-calculation · fix-arithmetic

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — mint and burn revert while dust residual remains |
| **Protocol** | Burve single (Uniswap V3 multi-range compounder) |
| **Vulnerable code** | `collectAndCalcCompound` overestimates mintable liquidity from dust |
| **Bug class** | Liquidity overestimate → transfer fail ("STF") → DoS |
| **Finding** | Pashov Audit Group — Burve, Mar 2025 · #57722 · H-01 |
| **Report** | [Burve-security-review_2025-03-05](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-03-05.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Every `mint`/`burn` runs `compoundV3Ranges` → `collectAndCalcCompound`.
2. With 2 equal ranges and 1 wei residual, nominal liq is computed as 14.
3. Real mintable liquidity is 0 (1 wei cannot split across 2 ranges).
4. Compound tries to transfer more than available → `"STF"` → mint/burn DoS.

---

## The vulnerable code

```solidity
mintNominalLiq = nominal - 2 * rangeCount; // @> VULN: residual treated as fully mintable
// later:
if (req0 > residual0) revert("STF");
```

**Fix:** dust floor or caller-supplied compound liquidity cap.

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Burve
    participant Attacker

    User->>Burve: mint shares
    Attacker->>Burve: donate 1 wei dust
    User->>Burve: burn
    Note over Burve: collectAndCalcCompound = 14
    Burve-->>User: revert STF
```

## Impact

Liveness failure on entry and exit; attacker can frontrun with dust donations.

## Fix

**Keep one wei per range out of the balance the compound is sized from.** `collectAndCalcCompound`
subtracts `rangeCount` wei from each token's residual before it computes how much liquidity the
balance can mint. This is the fix Burve shipped in the fixes-review commit listed in the report
([`61419ff`, `src/single/Burve.sol`](https://github.com/itos-finance/Burve/blob/61419ff42e43ee945e22a9ac3e1b743248b306b3/src/single/Burve.sol)).
The PoC's `_compound` also gets its cost line corrected (see Provenance). Storage layout and
the external interface are unchanged.

```diff
     function collectAndCalcCompound() public view returns (uint256 mintNominalLiq) {
-        uint256 bal0 = residual0();
-        uint256 bal1 = residual1();
+        uint256 bal0 = residual0() > rangeCount ? residual0() - rangeCount : 0; // FIX: keep 1 wei per range for round-up
+        uint256 bal1 = residual1() > rangeCount ? residual1() - rangeCount : 0; // FIX: keep 1 wei per range for round-up
         uint256 amount0InUnitLiqX64 = 1e18;
         uint256 amount1InUnitLiqX64 = 1e18;
         uint256 nominalLiq0 = (bal0 << 64) / amount0InUnitLiqX64;
@@
         liq = collectAndCalcCompound();
         compoundedLiq = liq;
         if (liq == 0) return 0;
-        // Overestimate: requires `liq` wei of residual token0, but only 1 wei exists.
-        uint256 req0 = liq;
+        // Cost of minting `liq`: each range mints ceil(liq / rangeCount), its token0 (1e18 per 2^64 liq) rounded up.
+        uint256 req0 = rangeCount * ((((liq + rangeCount - 1) / rangeCount) * 1e18 + (1 << 64) - 1) >> 64);
         uint256 r0 = residual0();
```

**Why it stops the exploit.** The attack needs 1 wei of dust to be sized as 14 units of
liquidity, more than the dust can pay for once each of the 2 ranges rounds its amount up. With
the fix, 1 wei minus the 2 wei kept back is 0, so `mintNominalLiq` is 0 and the compound is
skipped. The PoC's run requires the overestimate of 14, so it reverts with `overestimate 14`.
Replaying its steps by hand against the patched Burve, the burn of 1e18 shares after the 1 wei
donation pays out 1e18 of each token and the following mint of 1e18 goes through; both reverted
with `STF` on the original code.

**Provenance.** Pashov's recommendation was to let the caller pass a liquidity amount computed
off-chain and have the contract check it. Burve instead changed `collectAndCalcCompound` in
commit `61419ff`: "when split into n ranges the amount of tokens required can be rounded up", so
it subtracts `distX96.length` (the range count) from each collected balance before sizing, and
keeps its existing `- 2 * distX96.length` liquidity margin. The patch applies that change to the
PoC's two balance reads. The PoC's `_compound` charged 1 wei of token0 per unit of liquidity,
although its own formula prices 2^64 units at 1e18 tokens, so on that model any residual above
2 wei would still revert after the fix. The patched copy charges what the ranges cost, per range
and rounded up, as Burve's compound does. Under that cost the original sizing still needs 2 wei
for 1 wei of dust (and 4 wei for 3 wei), so the sizing change is what removes the DoS.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available.sol](patch/src/test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available.sol);
[test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available_patch.sol](test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1 wei of dust sized as 14 liquidity; burn and mint both revert |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `overestimate 14`; by hand, the compound is 0, burn pays 1e18 of each token, mint of 1e18 succeeds |
| `test_patched_compoundsFeesAndMintBurnStillWork` (functionality) | PASS: 1e15 of fees compound to 18446744073709510 liquidity, at most 2 wei left idle; mint and burn work |
| `test_patched_compoundNeverOverdraws` (fuzz, 256 runs) | PASS: for residuals up to 1e36 and 1 to 8 ranges, the compound never needs more than Burve holds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Burve. "Go to the fix" stops on the balance read that keeps the dust
back, where the compound is sized at 0 instead of 14.

## Sources

- [AuditVault finding #57722](https://github.com/Auditware/AuditVault/blob/main/findings/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available.md)
- [Pashov Burve review 2025-03-05](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-03-05.md)
