# QuantAMM: tokenIndex minus 4 uses a token weight as its own multiplier

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44295-token-index-error-in-getnormalizedweights-calculates-incorre.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A withdrawal pays 600e18 of token 4 instead of the fair 200e18. LPs keep 400e18 instead of 800e18 |
| **Vulnerable contract** | `QuantAMMWeightedPool._getNormalizedWeights` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | second-slot multiplier index is reset to 0 |

## TL;DR

For a pool with more than 4 tokens, the multiplier for token 4 lives at index 4 of the second weight word. The code subtracts 4 from `tokenIndex` first, so the index is 0 and the weight is passed as the multiplier. With weight `0.2e18`, multiplier wrongly `0.2e18`, and 2 blocks elapsed, the normalized weight is `0.6e18` instead of `0.2e18`. A withdrawal of the 1000e18 reserve pays 600e18.

## The vulnerable code

```solidity
tokenIndex = this.shiftIndex(tokenIndex);
// shiftIndex returns tokenIndex - 4
// @> VULN: multiplier index collapses onto the weight slot
```

Do not subtract 4. The finding's mitigation is to leave `tokenIndex` at 4 so `secondFourWeights[tokenIndex]` is the multiplier.

## Root cause

The first slot correctly sets `tokenIndex = 4` and reads multipliers at indices 4 through 7. The second slot then does `tokenIndex - 4`, which the comment in the report calls out as resetting the index to 0. Weight and multiplier become the same stored value, and `calculateBlockNormalisedWeight` treats a 0.2 wad weight as a per-block multiplier.

## Preconditions

- `nTokens` is 5.
- Token 4 weight is `2e17`. The real multiplier at index 4 is 0.
- Time since the last update is fixed at 2 so the result does not depend on the chain clock.
- The pool reserve of token 4 is `1000e18`.

## Attack walkthrough

1. `withdrawToken4` loads normalized weights.
2. `shiftIndex` returns `4 - 4 = 0`.
3. Token 4 is interpolated with `secondFourWeights[0]`, the weight, as the multiplier.
4. The normalized weight is `6e17`.
5. The pool transfers `600e18`. The fair amount at weight `2e17` is `200e18`.
6. The pool is left holding `400e18`.

## Diagrams

```mermaid
flowchart TD
    A["Pool has 5 tokens and a 1000e18 token-4 reserve"] --> B["tokenIndex is set to 4 for the first slot"]
    B --> C["VULN shiftIndex subtracts 4"]
    C --> D["Multiplier slot is the weight 0.2e18"]
    D --> E["Normalized weight becomes 0.6e18"]
    E --> F["Withdrawal pays 600e18 instead of 200e18"]
    B --> G["Control keeps index 4 and multiplier 0"]
    G --> H["Fair withdrawal is 200e18"]
```

## Impact

LPs of token 4 lose `400e18` on this withdrawal: the caller receives 600 where a correct weight pays 200, and 400 remains in the pool instead of 800. Every later swap or join that reads normalized weight 4 is priced off the same wrong index.

## Fix

**Keep tokenIndex at 4 so second-slot multipliers stay at indices 4-7.** `_getNormalizedWeights` no longer decrements `tokenIndex` before reading the second weight word. Storage layout and the external interface are unchanged. This is the fix QuantAMM shipped ([commit 60815f2](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/60815f262748579cba99bafb640e7931d6f13c47)): that commit deletes `tokenIndex -= 4` in the real pool. In this PoC the same decrement is the `shiftIndex` call, so the patched copy skips it and leaves `tokenIndex` at 4.

```diff
         if (totalTokens > 4) {
-            tokenIndex = this.shiftIndex(tokenIndex);
+            // FIX: do not decrement tokenIndex; multipliers for tokens 4-7 stay at indices 4-7
             int256[] memory secondFourWeights = new int256[](8);
             secondFourWeights[0] = 2e17;
             secondFourWeights[4] = 0;
```

**Why it stops the exploit.** With `tokenIndex` left at 4, `calculateBlockNormalisedWeight` reads `secondFourWeights[4]`, the real multiplier `0`. Token 4's normalized weight stays `0.2e18`, so `withdrawToken4` would pay `200e18`. The run then requires the old buggy weight `6e17` and reverts with `buggy weight`, which rolls the withdrawal back: the pool keeps `1000e18` and the withdrawer holds `0`.

**Provenance.** Cyfrin's recommended mitigation is the same change: when there are more than 4 tokens, do not decrement `tokenIndex` by 4. QuantAMM shipped that in [60815f2](https://github.com/QuantAMMProtocol/QuantAMM-V1/commit/60815f262748579cba99bafb640e7931d6f13c47) and Cyfrin marked it verified. The commit also adds a 4-token early return as a gas optimisation; this patch adopts only the index fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44295-token-index-error-in-getnormalizedweights-calculates-incorre.sol](patch/src/test/44295-token-index-error-in-getnormalizedweights-calculates-incorre.sol); [test/44295-token-index-error-in-getnormalizedweights-calculates-incorre_patch.sol](test/44295-token-index-error-in-getnormalizedweights-calculates-incorre_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_token4_weight_uses_itself_as_multiplier` (control, original code) | PASS: weight `6e17`, paid `600e18`, pool left with `400e18` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy weight`; pool keeps `1000e18`, withdrawer holds `0`, token 4 weight is `2e17` |
| `test_patched_withdrawPaysFairToken4Share` (functionality) | PASS: weights `[0]` and `[4]` are `2e17`; withdrawal pays `200e18` and LPs keep `800e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the interpolation that now reads the multiplier at index 4.

## How to reproduce

```bash
cd 44295-token-index-error-in-getnormalizedweights-calculates-incorre_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44295-token-index-error-in-getnormalizedweights-calculates-incorre.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-12-17-cyfrin-quantamm-v1.2.md
- Provenance: Cyfrin QuantAMM v1.2, 2024-12-17, 0kage. Fixed in QuantAMMProtocol/QuantAMM-V1 commit 60815f2. Vulnerable indexing is in QuantAMMWeightedPool._getNormalizedWeights.
