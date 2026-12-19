# ULTI: slippage floor is scaled by 18 instead of 1e18

> **Vulnerability classes:** `vuln/arithmetic/precision-loss` · `vuln/defi/slippage`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43910-c-01-critical-precision-loss-in-slippage-protection-calculat.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | About 100 input tokens taken from the protocol reserve. The swap returned 0.001 ULTI |
| **Vulnerable contract** | `UltiVault.swapInputForUlti` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Slippage minimum scaled by 18 instead of 1e18 |

## TL;DR

`_swapInputTokenForUlti` computes the expected ULTI as `inputAmount * 18 / twap`. The review says the scale is `1e18`. On a 100 token swap at a 1e18 TWAP the expected output is 1800 wei. `MAX_SWAP_SLIPPAGE_BPS` is `3 * 33` = 99, so the internal floor is 1782 wei. After the attacker buys ULTI out of the pool, the vault's 100 token reserve swaps for 0.001 ULTI and the check passes. Selling the ULTI back returns about 100 input tokens to the attacker. The `1e18` scale reverts that swap.

## Background

Pashov Audit Group's ULTI November review, finding C-01. The published fix on the token replaces `18` with `1e18`. The constant comment in the review is "Maximum allowed slippage for swaps in basis points (0.99%)" and the code is `3 * ULTI_NUMBER` with `ULTI_NUMBER` of 33.

## The vulnerable code

```solidity
uint256 expectedUltiAmountWithoutSlippage = inputAmountToSwap * 18 / twap; // @> VULN
uint256 minUltiAmountInternal = (expectedUltiAmountWithoutSlippage * (10000 - MAX_SWAP_SLIPPAGE_BPS)) / 10000;
uint256 effectiveMinUltiAmount = minUltiAmount > minUltiAmountInternal ? minUltiAmount : minUltiAmountInternal;
```

The fix is `inputAmountToSwap * 1e18 / twap`. For this swap that floor is 99.01 ULTI, and the pool only returns 0.001.

## Root cause

A whole number `18` is used where the TWAP's 18-decimal scale belongs. The minimum collapses by 1e18 / 18, which for any normal size is dust, so the internal slippage guard no longer rejects a manipulated fill.

## Preconditions

- The vault holds 100 input tokens and the TWAP is 1e18. The caller sets `minUltiAmount` to 1.
- The pool starts at 10000 input and 10000 ULTI. The attacker can buy ULTI before the vault swap.

## Attack walkthrough

1. The attacker swaps a large input amount and leaves the pool with a few dozen ULTI.
2. The vault swaps its 100 token reserve. Expected output is 1800 wei and the floor is 1782 wei.
3. The pool pays 0.001 ULTI, which is above 1782 wei, so the swap stands.
4. The attacker sells the ULTI back and is ahead by about 100 input tokens.
5. The control uses `1e18`. The same pool state reverts with `slippage`.

## Diagrams

```mermaid
flowchart TD
    A["Attacker buys ULTI and skews the pool"] --> B["Vault swaps 100 input tokens"]
    B --> C["VULN expected output is 1800 wei"]
    C --> D["0.001 ULTI clears the 1782 wei floor"]
    D --> E["Attacker sells ULTI back"]
    E --> F["About 100 input tokens leave the protocol reserve"]
```

## Impact

The protocol reserve loses 100 input tokens and the caller receives 0.001 ULTI. The attacker's input balance rises by 99999999999999999582 wei, just under 100 tokens. The corrected scale refuses the swap and the reserve stays put.

## Fix

**Scale the expected ULTI output by 1e18 instead of 18.** `swapInputForUlti` now computes `expectedUltiAmountWithoutSlippage` as `inputAmountToSwap * 1e18 / twap`. Storage layout and the external interface are unchanged. This is the scale the deployed ULTI token uses ([verified source](https://etherscan.io/address/0xf576e1f09e2eb4992d5ffdf68bec4ea489fa417d#code)): `_swapInputTokenForUlti` multiplies by `1e18`.

```diff
-        uint256 expectedUltiAmountWithoutSlippage = inputAmountToSwap * 18 / twap; // @> VULN: [S2] 18 instead of 1e18. 100e18 * 18 / 1e18 = 1800 wei.
+        uint256 expectedUltiAmountWithoutSlippage = inputAmountToSwap * 1e18 / twap; // FIX: 1e18 scale, as ULTI shipped after C-01.
```

**Why it stops the exploit.** After the same front-run, the vault still tries to swap its 100 input tokens with `minUltiAmount = 1` and TWAP `1e18`. Expected output is now `100e18`, so the 0.99 percent internal floor is `99.01e18`. The skewed pool still pays `0.001` ULTI, which is below that floor, so `swapInputForUlti` reverts with `slippage`. The whole `run()` is rolled back: the vault keeps `100e18` input tokens and the attacker extracts `0`.

**Provenance.** Pashov C-01 recommends multiplying by `1e18` instead of `18` ([ULTI November review](https://github.com/pashov/audits/blob/master/team/md/ULTI-security-review-November.md)). The live ULTI contract ships that scale. The GitHub repo `ulti-org/ulti-protocol-contract` is no longer public; the report lists fixes-review commit `f603232cdb5f06bea18ccf2c69f4479d71449871`. The deployed token also raised `MAX_SWAP_SLIPPAGE_BPS` from 99 to 132 for a separate finding (H-02); that change is not part of this patch. The PoC pool has no fee, and `swapFixed` already used the `1e18` scale as the control.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat.sol](patch/src/test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat.sol); [test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat_patch.sol](test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_slippage_floor_is_1782_wei` (control, original code) | PASS: internal min 1782, fill 0.001 ULTI, extracted 99999999999999999582 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `slippage`; vault keeps 100e18 input tokens, extracted stays 0 |
| `test_patched_honestSwapStillPaysUlti` (functionality) | PASS: 10-token swap at the starting pool, floor 9.901e18, fill 9990009990009990009 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the expected-output line, which now multiplies by `1e18`.

## How to reproduce

```bash
cd 43910-c-01-critical-precision-loss-in-slippage-protection-calculat_exp
forge test -vv
```

`test_exploit_slippage_floor_is_1782_wei` logs the extracted amount and asserts the 1782 wei floor. `test_control_1e18_scale_reverts` asserts the fixed scale reverts. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43910-c-01-critical-precision-loss-in-slippage-protection-calculat.md
- Report: https://github.com/pashov/audits/blob/master/team/md/ULTI-security-review-November.md
