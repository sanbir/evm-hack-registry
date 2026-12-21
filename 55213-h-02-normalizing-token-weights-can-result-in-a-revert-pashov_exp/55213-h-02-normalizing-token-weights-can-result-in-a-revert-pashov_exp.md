# Burve — normalizing a single weight reverts the swap

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Burve |
| **Finding** | Pashov Audit Group H-02, AuditVault 55213 |
| **Vulnerable code** | `mulDivX256` requires `denominator > num` |
| **Harm** | The swap reverts and 1000 stays in the pool. The two-weight pool pays the trader 1000. |
| **Chain** | local synthetic |

## TL;DR

Weight normalization turns an amount into a fraction with `mulDivX256(weight, totalWeight)`. That helper requires the denominator to be strictly greater than the numerator. A one-element weight array has `weight == totalWeight`, so the require reverts, the swap reverts with it, and the 1000 underlying deposited into the pool stays there. Weights 1 and 3 of a total of 4 pass the check, and that pool pays the trader 1000.

## The vulnerable code

```solidity
self.weights[i] = FullMath.mulDivX256(
    self.weights[i],
    self.totalWeight
);
```

```solidity
require(denominator > num, "0");
```

The report says to set the element to `type(uint256).max` when the two values are equal.

## Root cause

A single weight is the whole total. The fixed-point helper rejects that equality, so normalization cannot finish and every swap that normalizes first reverts.

## Preconditions

The pool's only weight is 100 and `totalWeight` is 100. The swap calls `normalize` before paying. The trader has deposited 1000 underlying into the pool in the same transaction.

## Attack walkthrough

1. `weights(0)` equals `totalWeight`.
2. 1000 underlying is transferred into the pool.
3. `swap` calls `normalize`, which calls `mulDivX256(100, 100)`.
4. `require(denominator > num)` reverts. The swap frame reverts with it.
5. The pool still holds 1000 and the trader has received nothing.
6. The control pool has weights 1 and 3. Both are below 4, normalization succeeds, and the trader is paid 1000.

## Diagrams

```mermaid
flowchart TD
    A["Single weight equals totalWeight"] --> B["1000 is deposited"]
    B --> C["VULN: mulDivX256 reverts"]
    C --> D["Swap reverts and 1000 stays"]
    D --> E["Weights 1 and 3 pay 1000"]
```

## Impact

The swap cannot complete, so the 1000 underlying that entered the pool in this call does not come back out. A pool whose weights are not equal to the total pays the trader that 1000.

## Remediation

When `weight == totalWeight`, store the full-scale value, `type(uint256).max`, instead of calling `mulDivX256`.

## Fix

**Store `type(uint256).max` when a weight equals `totalWeight`.** `normalize` writes `type(uint256).max` when `weights[i] == totalWeight` and still calls `mulDivX256` otherwise. `mulDivX256` is unchanged, including `require(denominator > num, "0")`. Storage layout and the external interface are unchanged.

```diff
    function normalize() public {
        uint256 n = weights.length;
        for (uint256 i; i < n; ++i) {
-            weights[i] = mulDivX256(weights[i], totalWeight);
+            weights[i] = weights[i] == totalWeight ? type(uint256).max : mulDivX256(weights[i], totalWeight);
        }
    }
```

**Why it stops the exploit.** The run deposits 1000 underlying and calls `swap` on a pool whose only weight equals `totalWeight` (both 100). That assignment now stores `type(uint256).max` and does not call `mulDivX256`, so the swap transfers the 1000 to the trader. `run()` then reverts with `single weight swapped`. The revert rolls the deposit and the payment back: the pool's balance is 0 and the trader receives 0. A two-weight pool (weights 1 and 3 of a total of 4) still scales through `mulDivX256` to 2.5e17 and 7.5e17 and pays 1000.

**Provenance.** This is the branch Burve shipped in `ClosureDistImpl.normalize` ([`Closure.sol` at `e89ebff`](https://github.com/itos-finance/Burve/blob/e89ebff2c7daafc98e94c66e4273e4c366949c76/src/multi/Closure.sol)), the fixes-review commit named in the Pashov report. The reviewed commit `f0597768` always calls `mulDivX256`. Pashov's recommendation is the same equality branch. The synthetic model has no `totalWeight = 0` sentinel after the loop, so that pre-existing write from the real function is not added.

**Verified with Foundry.** The patched copy is
[patch/src/test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov.sol](patch/src/test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov.sol);
[test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov_patch.sol](test/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the swap reverts, 1000 stays in the pool, and the two-weight pool pays 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `single weight swapped`; pool balance 0, trader paid 0, the 1000 deposit is rolled back |
| `test_patched_singleAndTwoWeightSwapsPay` (functionality) | PASS: the one-weight swap stores `type(uint256).max` and pays 1000; weights 1 and 3 of 4 become 2.5e17 and 7.5e17 and that pool pays 1000; `mulDivX256(100, 100)` still reverts with `0` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the assignment that stores `type(uint256).max` instead of calling `mulDivX256`.

## How to reproduce

```bash
cd 55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55213-h-02-normalizing-token-weights-can-result-in-a-revert-pashov.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md
- Reviewed tree: https://github.com/itos-finance/Burve/tree/f0597768fee2d00c17429941f4721475e1ca5723
