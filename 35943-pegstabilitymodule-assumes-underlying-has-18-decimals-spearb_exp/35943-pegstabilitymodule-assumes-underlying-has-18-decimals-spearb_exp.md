# Euler PSM — a 6-decimal underlying is quoted as if it had 18

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb_exp.sol](test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **0.000001 eUSD**, bought for **1** unit of USDC, redeems the PSM's **1,000,000 USDC** |
| **Protocol** | Euler EVK `PegStabilityModule.quoteToUnderlyingGivenIn` |
| **Vulnerable code** | The quote divides by the 18-decimal `PRICE_SCALE` and never reads `underlying.decimals()` |
| **Bug class** | Decimal mismatch between an 18-decimal synth and a 6-decimal underlying |
| **Finding** | Spearbit — Euler EVK, April 2024 · id 35943 |
| **Report** | [Euler Spearbit review, April 2024](https://github.com/spearbit/portfolio/blob/master/pdfs/Euler-Spearbit-Security-Review-EVK-April-2024.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.md) |
| **Status** | Fixed by documenting `conversionPrice = 10**underlyingDecimals` for a 1:1 peg. Reproduced here as a local synthetic of the unscaled quote. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The synth is 18 decimals. USDC is 6. The quote treats one synth wei as one underlying wei.

The PSM holds **1,000,000 USDC** (`1_000_000e6` units). The attacker buys `1_000_000e6` synth wei, which is **0.000001 eUSD**, for **1** USDC unit at a fair desk. `swapToUnderlyingGivenIn` pays **1,000,000 USDC** and empties the module.

The scaled quote of the same input is **1** unit. The module would have kept **999,999.999999 USDC**.

`run()` does not warp. The fee is 0 so the decimal gap is the whole difference.

## The vulnerable code

```solidity
function quoteToUnderlyingGivenIn(uint256 amountIn) public view returns (uint256) {
    // @> VULN: 18-decimal PRICE_SCALE, underlying.decimals() is never read
    return amountIn * (BPS_SCALE - TO_UNDERLYING_FEE) / BPS_SCALE * PRICE_SCALE / PRICE_SCALE;
}
```

`PRICE_SCALE` is `1e18`. The multiplication cancels. A 12-decimal gap between the tokens is never applied. The fixed quote divides by `10 ** (18 - underlying.decimals())`, which is `1e12` for USDC.

## Root cause

Swap amounts are quoted in the synth's decimals. The module was written as if every underlying also had 18. USDC does not. One human unit of synth is `1e18` wei and one human unit of USDC is `1e6` units, so an unscaled 1:1 quote overpays the underlying by `1e12`.

## Preconditions

- The PSM holds **1,000,000 USDC**.
- The attacker can buy eUSD at the human peg. Here **1** USDC unit buys `1_000_000e6` synth wei.
- `TO_UNDERLYING_FEE` is 0.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Pay **1** USDC unit to the fair desk. Receive `1_000_000e6` eUSD wei (**0.000001 eUSD**).
2. `quoteToUnderlyingGivenIn` returns `1_000_000e6`. The fair scaled quote is **1**.
3. `swapToUnderlyingGivenIn` burns the synth and transfers **1,000,000 USDC** to the attacker.
4. The PSM balance is **0**.

Control: the same swap on the scaled module returns **1** unit and leaves `1_000_000e6 - 1` in the PSM.

## Diagrams

```mermaid
flowchart TD
  A["PSM holds 1000000 USDC"] --> B["Attacker buys 0.000001 eUSD for 1 unit"]
  B --> C["Quote ignores the 6 decimal underlying"]
  C --> D["Quoted out is 1000000 USDC"]
  D --> E["Swap transfers the whole reserve"]
  E --> F["Fair scaled quote of the same input is 1 unit"]
```

## Impact

The attacker spends **1** unit of USDC and receives **1,000,000 USDC**. The PSM reserve is drained. Every 6-decimal underlying quoted this way is overpaid by `10^12` against the synth.

## Remediation

Scale the quote by `10 ** (18 - underlying.decimals())`, or set `conversionPrice` to `10**underlyingDecimals` for a 1:1 peg and divide by that price instead of treating raw amounts as equal.

## Fix

**Set the PSM's conversion price to 10\*\*underlyingDecimals instead of 1e18.** The quote already
multiplies by a conversion price (`priceScale`) and divides by `1e18`; the bug is that the price
is hard-coded to `1e18`, which is only a 1:1 peg for an 18-decimal underlying. The patched
constructor sets it to `10 ** underlying.decimals()` (`1e6` for USDC). The quote formula, the
storage layout and the external interface are unchanged. This is the fix Euler shipped
([commit f97807d8](https://github.com/euler-xyz/euler-vault-kit/commit/f97807d8eb6d5d1f1c072c3ba6388b662fb7c9dd)).

```diff
 contract PegStabilityModule {
     uint256 public constant BPS_SCALE = 10_000;
-    uint256 public priceScale = 1e18;
+    uint256 public priceScale; // conversion price: underlying units per 1e18 synth, 10**underlyingDecimals = 1:1 peg
     uint256 public constant TO_UNDERLYING_FEE = 0;
 
     Synth public synth;
     Underlying public underlying;
 
     constructor(Synth synth_, Underlying underlying_) {
         synth = synth_;
         underlying = underlying_;
+        priceScale = 10 ** underlying_.decimals(); // FIX: 1:1 peg in underlying units (1e6 for USDC), not 1e18
     }
 
     function quoteToUnderlyingGivenIn(uint256 amountIn) public view virtual returns (uint256) {
-        // @> VULN: 18-decimal priceScale, underlying.decimals() is never applied
+        // FIX: priceScale is 10**underlying.decimals(), so 1e18 synth wei quotes as 1e6 USDC units
         return amountIn * (BPS_SCALE - TO_UNDERLYING_FEE) / BPS_SCALE * priceScale / 1e18;
     }
```

**Why it stops the exploit.** The attack redeems 1,000,000e6 synth wei (0.000001 eUSD, bought for
1 USDC unit) at the PSM. With the conversion price at `1e6` the quote is
`1,000,000e6 * 1e6 / 1e18 = 1`, the synth's fair value, instead of the 1,000,000 USDC reserve. The
swap pays 1 unit, the run's check that the quote equals the reserve (`require(quoted == RESERVE)`)
reverts with `quote`, and the whole run is rolled back: the PSM keeps all 1,000,000 USDC and the
attacker holds none.

**Provenance.** Euler's commit f97807d8 makes every quote `... * conversionPrice / PRICE_SCALE`
with a conversion price passed to the constructor; the follow-up Natspec (commit d976be34) and the
current source document `_conversionPrice = 10**underlyingDecimals` as the 1:1 peg, `1e6` for a
6-decimal underlying. Spearbit marked the commit as mitigating the issue. In this PoC the quote
already has that form, with `priceScale` as the conversion price fixed at `1e18`. Upstream the
deployer passes the price; here the `Exploit` deploys the PSM without a price argument, so the
patched constructor sets the documented 1:1 value from `underlying.decimals()` instead. Spearbit's
recommendation (scale the quotes by the tokens' decimals, as the Remediation above describes) gives
the same result for a 1:1 peg.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.sol](patch/src/test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.sol);
[test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb_patch.sol](test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeems_one_million_usdc_for_one_unit` (control, original code) | PASS: PSM pays 1,000,000e6 USDC units for 1,000,000e6 synth wei; reserve 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `priceScale` is 1e6; `run()` reverts with `quote`; PSM keeps 1,000,000e6, attacker holds 0; the same input quotes as 1 unit |
| `test_patched_redeemsOneSynthForOneUsdc` (functionality) | PASS: 1 eUSD quotes as 1e6; 100 eUSD redeems for 100 USDC, synth burned, reserve down by 100 USDC only |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed PSM. "Go to the fix" stops on the quote, which now returns 1 unit.

## Sources

- [AuditVault finding 35943](https://github.com/Auditware/AuditVault/blob/main/findings/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.md)
- [Spearbit Euler EVK review, April 2024](https://github.com/spearbit/portfolio/blob/master/pdfs/Euler-Spearbit-Security-Review-EVK-April-2024.pdf)
- Fixed module: [euler-xyz PegStabilityModule.sol](https://github.com/euler-xyz/euler-vault-kit/blob/master/src/Synths/PegStabilityModule.sol)

### Taxonomy

- `severity/high`
- `vuln/arithmetic/decimal-mismatch`
- `vuln/logic/price-calculation`
