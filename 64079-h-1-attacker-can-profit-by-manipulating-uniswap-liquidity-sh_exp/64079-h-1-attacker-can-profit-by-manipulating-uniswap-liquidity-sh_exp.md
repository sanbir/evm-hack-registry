# stNXM — attacker profits by manipulating Uniswap liquidity via slot0

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.md -->
<!-- date: 2025-11 -->

**AuditVault taxonomy:** lang/solidity · platform/sherlock · severity/high · vuln/oracle/spot-price · trigger/flash-loan · genome: spot-price · price-manipulation

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Inflated ERC4626 withdrawal paid from free liquidity after same-tx Uniswap slot0 manipulation; residual stakers lose value |
| **Protocol** | stNXM by EaseDeFi |
| **Bug class** | dexBalances reads Uniswap V3 slot0 spot price to value LP inside totalAssets |
| **Finding** | Sherlock 0xpetern et al. (H-1) · #64079 |
| **Report** | https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

dexBalances reads Uniswap V3 slot0 spot price to value LP inside totalAssets

**HARM:** Inflated ERC4626 withdrawal paid from free liquidity after same-tx Uniswap slot0 manipulation; residual stakers lose value

---

## Root cause

dexBalances reads Uniswap V3 slot0 spot price to value LP inside totalAssets

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant P as Uniswap pool
    participant V as stNXM vault
    A->>V: requestWithdraw shares
    A->>P: large swap inflate reserve1
    Note over V: slot0 spot price moves
    A->>V: withdrawFinalize
    V-->>A: inflated wNXM payout
```

## Impact

Inflated ERC4626 withdrawal paid from free liquidity after same-tx Uniswap slot0 manipulation; residual stakers lose value

## Fix

**Value the vault's Uniswap liquidity at a 30-minute TWAP instead of slot0().** `dexBalances()`
now prices the vault's LP at the pool's time-weighted average price over the last 1800 seconds,
the fix EaseDeFi shipped ([stNXM-Contracts commit 40630a0](https://github.com/EaseDeFi/stNXM-Contracts/commit/40630a0d88fdd663803afb73dfb9437ae01707ed)).
The PoC's mock pool had no oracle, so the patched copy gives it the price accumulator a real
Uniswap V3 pool already has (`observe()`). The vault's storage layout and interface and the
`Exploit`/`Attacker` contracts are unchanged.

```diff
+    uint32 public constant TWAP_PERIOD = 1800; // FIX: 30 minutes, as in the stNXM fix
+
     function dexBalances() public view returns (uint256 assetsAmount, uint256 sharesAmount) {
-        // FIX: use TWAP (OracleLibrary.consult) instead of slot0().
-        // Reduced PositionValue.total(nfp, tokenId, sqrtRatio): vault owns
-        // full-range liquidity ≈ current reserves. sqrtRatio drives the value
-        // (after a manipulative swap, reserve1 is inflated and sqrtRatio rises).
-        (uint160 sqrtRatio, , , , , , ) = dex.slot0(); // @> VULN: manipulable spot price via slot0()
-        sqrtRatio; // price is reflected in live reserves after swap
-        sharesAmount = dex.reserve0();
-        assetsAmount = dex.reserve1();
+        // FIX: 30-minute TWAP (OracleLibrary.consult) instead of the slot0() spot price.
+        uint256 twapPrice = uint256((dex.observe(0) - dex.observe(TWAP_PERIOD)) / int256(uint256(TWAP_PERIOD)));
+        // Reduced PositionValue.total(nfp, tokenId, twapPrice): the vault owns the
+        // full-range liquidity k = x * y, which holds x = sqrt(k / p) shares and
+        // y = sqrt(k * p) assets at price p, whatever the spot reserves are now.
+        uint256 k = dex.reserve0() * dex.reserve1();
+        sharesAmount = _sqrt((k * 1e18) / twapPrice);
+        assetsAmount = _sqrt((k * twapPrice) / 1e18);
     }
```

The mock pool records an observation on every price change (`_syncPrice()` calls
`_writeObservation()`); `observe(secondsAgo)` returns the price accumulator at that time. The full
diff, including the pool's accumulator and a small integer `_sqrt`, is
[patch/fix.diff](patch/fix.diff).

**Why it stops the exploit.** The attack swaps 10000 wNXM into the pool and finalizes its queued
withdrawal in the same transaction. That swap moves the spot reserves from 1000 : 1000 to about
90.9 : 11000, but the new price has been in effect for 0 seconds, so the 30-minute TWAP is still
1.0 and the vault's LP is valued at about 1000 wNXM, not 11000. `totalAssets()` stays at about
21000 and the 10000 queued shares are paid 6999.999999999999999998 wNXM (the fair 7000, less
rounding) instead of 10333.33. That is less than the 10000 wNXM the attacker put into the pool,
so `run()`'s payout bookkeeping (`balAfter - balBefore + SWAP_IN`) underflows (Panic 0x11) and
the whole run reverts: nothing is withdrawn and the vault keeps its 20000 wNXM of free liquidity.

**Provenance.** The Sherlock judging thread links EaseDeFi's fix commit 40630a0, which replaces
`dex.slot0()` with `OracleLibrary.consult(address(dex), 1800)`, as the finding recommended. The
commit also changes tranche handling and mint slippage; only the TWAP change belongs to this bug.
As committed, the new line passes `consult()`'s (tick, liquidity) tuple to
`OracleLibrary.getSqrtRatioAtTick`, which that library does not define; the repository's main
branch now reads `(int24 meanTick, ) = OracleLibrary.consult(address(dex), 1800)` and
`TickMath.getSqrtRatioAtTick(meanTick)`. The patch adopts that intent in the PoC's reduced model:
the mock pool's price is a plain ratio rather than a sqrt price, and before its first observation
the pool assumes the seed price, as for an established pool.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.sol](patch/src/test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.sol);
[test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh_patch.sol](test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the withdrawal pays 10333.33 wNXM against a fair 7000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic 0x11; the same steps run by hand pay 6999.999999999999999998 wNXM after the swap moved the pool to 11000 wNXM, and the other stakers keep their fair share of free liquidity |
| `test_patched_withdrawPaysFairRate` (functionality) | PASS: an honest withdrawal of 10000 of 30000 shares pays exactly 7000 wNXM |
| `test_patched_twapFollowsSustainedPrice` (functionality) | PASS: a price set this block is not reflected, half the window moves the valuation part of the way, a price held for 30 minutes is fully reflected (about 11000 wNXM) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the TWAP read in `dexBalances()`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.md)
- Report: https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging
- Reduced source provenance: github.com/sherlock-audit/2025-11-stnxm-by-easedefi stNXM.sol dexBalances
