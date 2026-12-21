# infiniFi — applyLosses over-slashes later buckets by shrinking the denominator

> **Vulnerability classes:** vuln/arithmetic/rounding-direction · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | infiniFi LockingController |
| **Finding** | Spearbit / R0bert, AuditVault 55051 |
| **Vulnerable code** | `applyLosses` — `mulDivUp` against a denominator that the loop itself decreases |
| **Harm** | Bucket 1 is short 26.341463414634146342 receipt tokens. Bucket 0 is credited 16.422881969587255612 extra assets. |
| **Chain** | local synthetic |

## TL;DR

`applyLosses` splits a loss across epoch buckets with `mulDivUp(bucket, loss, _globalReceiptToken)` and then subtracts the allocation from `_globalReceiptToken`. The next bucket divides by a smaller number, so the slashes sum to more than the loss. With buckets of 600 and 400 and a loss of 300, bucket 1 loses 146.341463414634146342 instead of 120. It is short 26.341463414634146342. Bucket 0 then redeems 16.422881969587255612 more of the remaining assets than a fair slash allows. Dividing by the stored `globalReceiptToken` on every iteration slashes 180 and 120 and credits nothing extra.

## The vulnerable code

```solidity
uint256 allocation = epochTotalReceiptToken.mulDivUp(_amount, _globalReceiptToken);
// @> VULN: the denominator is the shrinking local, so this bucket is slashed above its fair share.
_globalReceiptToken -= allocation;
```

The fix uses the state variable `globalReceiptToken`, which is not reduced inside the loop, as the denominator.

## Root cause

`_globalReceiptToken` is both the denominator and the running remainder. Decreasing it inside the loop changes the base of every later `mulDivUp`. The sum of the ceils exceeds `_amount`, and the value written back to `globalReceiptToken` is that remainder rather than `global - loss`.

## Preconditions

At least two buckets have receipt balances. A loss is applied. Here the buckets are 600 and 400 and the loss is 300. No privileged role beyond whoever is allowed to call `applyLosses` is required for the math to over-slash. The synthetic calls it directly so the accounting is the thing under test.

## Attack walkthrough

1. Bucket 1 starts at 400. Bucket 0 starts at 600. Assets are 1000.
2. The first slash is ceil(600 * 300 / 1000) = 180. The local denominator becomes 820.
3. The second slash is ceil(400 * 300 / 820) = 146.341463414634146342. Bucket 1 is left at 253.658536585365853658, short 26.341463414634146342 versus the fair 280.
4. Assets fall by the real loss only, to 700. Receipts left are 673.658536585365853658. Bucket 0's pro-rata claim is 436.422881969587255612, which is 16.422881969587255612 above the fair 420. That extra is paid to the bucket-0 holder.

The control divides both buckets by the original 1000. The slashes are 180 and 120. They sum to the loss. There is no extra credit.

## Diagrams

```mermaid
flowchart TD
    A["Buckets 600 and 400, loss 300"] --> B["First slash uses denominator 1000 and takes 180"]
    B --> C["VULN: second slash divides by 820"]
    C --> D["Bucket 1 loses 146.34 instead of 120"]
    D --> E["Bucket 0 redeems 16.42 extra assets"]
    E --> F["Fair path divides both by 1000 and credits nothing extra"]
```

## Impact

The later bucket holder loses 26.341463414634146342 receipt tokens beyond a pro-rata slash. The earlier bucket holder is paid 16.422881969587255612 assets they would not receive if every bucket divided by the original total.

## Remediation

Divide every bucket by the pre-slash `globalReceiptToken`. Do not decrement the denominator inside the loop. Write `globalReceiptToken` from that original total minus the loss, not from the running local.

## Fix

**Divide every bucket by the pre-slash receipt total.** The second bucket's slash divides by the stored `globalReceiptToken`, and that total is reduced once by the sum of the allocations. Nothing else changes: no new storage, and the external interface is the same. This is the denominator rule infiniFi shipped in [b9af8df](https://github.com/InfiniFi-Labs/infinifi-contracts/commit/b9af8df1cc3ac41ae53927c4010390f64a0b2c9f), in the form the public controller still uses ([`LockingController.applyLosses`](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/89b7c02dc9ab7195700c65f383823cf7dc6f4e23/src/locking/LockingController.sol#L466-L480)).

```diff
         uint256 _globalReceiptToken = globalReceiptToken;
         uint256 epochTotalReceiptToken = bucket0;
         uint256 allocation = _mulDivUp(epochTotalReceiptToken, _amount, _globalReceiptToken);
-        _globalReceiptToken -= allocation;
+        uint256 globalReceiptTokenDecrement = allocation;
         bucket0 -= allocation;
         epochTotalReceiptToken = bucket1;
-        // @> VULN: the denominator is the shrinking local, so this bucket is slashed above its fair share.
-        allocation = epochTotalReceiptToken.mulDivUp(_amount, _globalReceiptToken);
-        _globalReceiptToken -= allocation;
+        // FIX: divide by the stored pre-slash total, not the local the first slash reduced.
+        allocation = epochTotalReceiptToken.mulDivUp(_amount, globalReceiptToken);
+        globalReceiptTokenDecrement += allocation;
         b1Slash = allocation;
         bucket1 -= allocation;
-        globalReceiptToken = _globalReceiptToken;
+        globalReceiptToken = _globalReceiptToken - globalReceiptTokenDecrement;
         assets -= _amount;
```

**Why it stops the exploit.** With buckets of 600 and 400 and a loss of 300, the second slash is now `ceil(400 * 300 / 1000) = 120`. Bucket 0 is left at 420 and bucket 1 at 280. The receipt total and the asset accounting are both 700, so bucket 0's claim is 420 and the surplus transfer is 0. The run still requires the slash to be `120 + 26.341463414634146342`, so `run()` reverts with `slash is not the unfair amount`. The revert rolls the call back: both buckets stay at 600 and 400, the book still holds 1000e18, and the caller is paid 0.

**Provenance.** Spearbit recommended dividing by the state variable `globalReceiptToken` instead of the local the loop decrements. infiniFi marked that fixed in `b9af8df` and Spearbit verified it ([Cantina review](https://cantina.xyz/portfolio/d6c09146-05b0-4784-943e-17171b921edd)). That commit's repository is no longer public. The public `LockingController` keeps the pre-slash total as the denominator, sums the allocations in `globalReceiptTokenDecrement`, and writes `globalReceiptToken` as the snapshot minus that sum. This patch does that. The full function's `_min` cap and its reward-weight recompute are outside this reduction. Here the allocations are 180 and 120, so the sum equals the 300 loss and the receipt total written back is 700. The Remediation line above calls that write-back "the original total minus the loss"; the shipped code subtracts the summed allocations, which is the same number in this run.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio.sol](patch/src/test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio.sol); [test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio_patch.sol](test/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio_patch.sol) runs the same `Exploit` against it.

```bash
cd 55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_bucket_is_short_and_first_is_credited` (control, original code) | PASS: second slash is 146.341463414634146342, bucket 1 is short 26.341463414634146342, the caller is paid 16.422881969587255612 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `slash is not the unfair amount`; the book still holds 1000e18 and the caller is paid 0 |
| `test_patched_lossIsSplitByTheOriginalTotal` (functionality) | PASS: bucket 0 left at 420e18, bucket 1 at 280e18, slash 120e18, receipt total 700e18, extra paid 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed controller. "Go to the fix" stops on the second bucket's division by the stored `globalReceiptToken`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55051-incorrect-accounting-in-lockingcontrollerapplylosses-functio.md
- Spearbit report (infiniFi, March 2025, R0bert): https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf
- Vulnerable function: `InfiniFi-Labs/infinifi-protocol` `src/locking/LockingController.sol` `applyLosses` (fixed in commit b9af8d). The blamed lines are the `mulDivUp` against `_globalReceiptToken` and the decrement of that local.
