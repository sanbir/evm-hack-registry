# QuantAMM: a negative weight multiplier underflows and the swap reverts

> **Vulnerability classes:** `vuln/arithmetic/underflow` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44296-incorrect-handling-of-negative-multipliers-in-quantammweight.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The swap reverts. No trader can exit through the negative-multiplier weight |
| **Vulnerable contract** | `QuantAMMWeightedPool.calculateBlockNormalisedWeight` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Negative int256 cast to uint256 before subtraction |

## TL;DR

`calculateBlockNormalisedWeight` adds a positive multiplier and subtracts a negative one. The negative branch casts the multiplier to `uint256` first. The report's value, `-0.001e18`, becomes a word near `2^256`. Subtracting `mulUp` of that word from the `0.15e18` weight underflows, so `onSwap` reverts whenever `timeSinceLastUpdate` is not zero. Negating before `mulUp` returns a smaller positive weight and the swap can proceed.

## Background

Cyfrin's 17 December 2024 QuantAMM V1.2 review. The function is `QuantAMMWeightedPool.calculateBlockNormalisedWeight` at commit `7213401`, lines 505-521. QuantAMM fixed it in commit `31636cf` by multiplying `uint256(-multiplierScaled18)`. The playground timestamp is `1784893842`, so the elapsed time is not zero. `lastUpdate` stays 0.

## The vulnerable code

```solidity
if (_multiplier > 0) {
    return uint256(_weight) + FixedPoint.mulDown(uint256(multiplierScaled18), timeSinceLastUpdate);
} else {
    return uint256(_weight) - FixedPoint.mulUp(uint256(multiplierScaled18), timeSinceLastUpdate); // @> VULN: uint256(negative) is ~2^256, so this subtraction underflows
    // FIX: return uint256(_weight) - FixedPoint.mulUp(uint256(-multiplierScaled18), timeSinceLastUpdate);
}
```

`FixedPoint.mulUp` is the Balancer round-up. The product is taken in assembly so the huge cast still returns a huge quotient instead of aborting inside the multiply, which is the underflow the report describes on the subtraction.

## Root cause

`uint256(negativeInt)` is not the absolute value. It is the two's-complement bit pattern. The following subtraction is then `weight - enormous` and reverts under checked arithmetic. Every swap that needs this weight reverts with it.

## Preconditions

- The second weight from the report: `0.15e18` with multiplier `-0.001e18`.
- `timeSinceLastUpdate` is not zero. Here `lastUpdate` is 0 and the block timestamp is `1784893842`.

## Attack walkthrough

1. Call `onSwap` for 1 token.
2. The pool loads `block.timestamp - lastUpdate`.
3. The negative branch casts the multiplier and the subtraction reverts.
4. The low-level call returns false. Reserves do not move.
5. `calculateFixed` negates the multiplier first. The resulting weight is below `0.15e18` and still positive.

## Diagrams

```mermaid
flowchart TD
    A["Weight 0.15e18 and multiplier -0.001e18"] --> B["Elapsed time is not zero"]
    B --> C["VULN casts the negative multiplier to uint256"]
    C --> D["Subtraction underflows"]
    D --> E["onSwap reverts and the trader cannot exit"]
    B --> F["Fix negates before mulUp"]
    F --> G["Weight is smaller and still positive"]
```

## Impact

A swap against the falling weight does not execute. The trader who needs to sell that token cannot. The fixed formula at the same timestamp produces a positive weight below the stored `0.15e18`, which is the update the pool should have applied.

## Remediation

Subtract `FixedPoint.mulUp(uint256(-multiplierScaled18), timeSinceLastUpdate)`, which is the change in commit `31636cf`.

## Fix

**Negate the negative multiplier before the uint256 cast.** On the negative branch,
`calculateBlockNormalisedWeight` now subtracts
`FixedPoint.mulUp(uint256(-multiplierScaled18), timeSinceLastUpdate)`. Storage layout and the
external interface are unchanged. This is the fix QuantAMM shipped
([commit 31636cf](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/31636cf736e9f6eda09f569bceb4e8d9bd3137bb)).

```diff
         if (_multiplier > 0) {
             return uint256(_weight) + FixedPoint.mulDown(uint256(multiplierScaled18), timeSinceLastUpdate);
         } else {
-            return uint256(_weight) - FixedPoint.mulUp(uint256(multiplierScaled18), timeSinceLastUpdate); // @> VULN: uint256(negative) is ~2^256, so this subtraction underflows
+            return uint256(_weight) - FixedPoint.mulUp(uint256(-multiplierScaled18), timeSinceLastUpdate); // FIX: negate the multiplier before the uint256 cast
             // FIX: return uint256(_weight) - FixedPoint.mulUp(uint256(-multiplierScaled18), timeSinceLastUpdate);
         }
```

**Why it stops the exploit.** The swap needs the falling weight at timestamp `1784893842`.
With the fix, `uint256(-(-0.001e18))` is `0.001e18`, `mulUp` of that with the elapsed time is
`1784894`, and the weight is `149999999998215106` instead of underflowing. `onSwap(1 ether)`
returns `149999999998215106`. The PoC's `require(swapFailed, "negative-multiplier swap reverted")`
then fails, so `run()` reverts.

**Provenance.** Cyfrin's recommendation was to multiply by `-1` before the `uint256` cast.
QuantAMM shipped that change in `QuantAMMWeightedPool.sol` at commit `31636cf`
(`uint256(-multiplierScaled18)`). The patch applies that one-line negation to this PoC's model.
The rest of that commit is unrelated packing and test edits.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight.sol](patch/src/test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight.sol);
[test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight_patch.sol](test/44296-incorrect-handling-of-negative-multipliers-in-quantammweight_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_negative_multiplier_reverts_swap` (control, original code) | PASS: the swap reverts; the negated formula returns a weight below `0.15e18` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `negative-multiplier swap reverted`; weight `149999999998215106`; `onSwap(1 ether)` returns that amount |
| `test_patched_negativeAndPositiveWeightsStillWork` (functionality) | PASS: negative multiplier lowers the weight, positive multiplier raises it, `dt = 0` keeps `0.15e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the negative branch that now negates
the multiplier before `mulUp`.

## How to reproduce

```bash
cd 44296-incorrect-handling-of-negative-multipliers-in-quantammweight_exp
forge test -vv
```

The test warps to `1784893842` before `run`. `test_negative_multiplier_reverts_swap` asserts the swap reverted and the fixed weight is strictly below `0.15e18`. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44296-incorrect-handling-of-negative-multipliers-in-quantammweight.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-12-17-cyfrin-quantamm-v1.2.md
- Blamed lines: https://github.com/QuantAMMProtocol/QuantAMM-V1/blob/7213401491f6a8fd1fcc1cf4763b15b5da355f1c/pkg/pool-quantamm/contracts/QuantAMMWeightedPool.sol#L505-L521
- Fix: https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/31636cf736e9f6eda09f569bceb4e8d9bd3137bb
