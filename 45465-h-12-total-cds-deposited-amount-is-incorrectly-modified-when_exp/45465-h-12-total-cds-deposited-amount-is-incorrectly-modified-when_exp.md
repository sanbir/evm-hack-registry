# Autonomint: a lossy CDS withdrawal corrupts totalCdsDepositedAmount

> **Vulnerability classes:** reward-accounting · locked-funds · integer-bounds
>
> **Reproduction:** deploys the REAL audited Autonomint protocol (full `Core_logic` +
> `lib` at Sherlock snapshot `0d324e04d4c0ca306e1ae4d4c65f0cb9d681751b`) with minimal
> real doubles only for the opaque external venues (Ionic, WETH, Synthetix, RedStone
> oracle) and the repo's own `EndpointV2Mock` LayerZero stack. No mainnet fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/738 -->
<!-- date: 2024-11 -->

## Root cause

Before calling the library, `CDS.withdraw` overwrites `cdsDepositDetails.depositedAmount`
with the loss-adjusted return value. `CDSLib.withdrawUserWhoNotOptedForLiq` then decrements
the aggregate by that already-reduced amount:

```solidity
// lib/CDSLib.sol  (withdrawUserWhoNotOptedForLiq)
totalCdsDepositedAmount -= params.cdsDepositDetails.depositedAmount;      // loss-adjusted!
params.omniChainData.totalCdsDepositedAmount -= params.cdsDepositDetails.depositedAmount;
```

Removing a 4,000 position that returned only 3,962 leaves the aggregate too high; all
subsequent cumulative-value math is computed on the wrong total, stranding USDa.

Vulnerable sources: [`src/lib/CDSLib.sol`](src/lib/CDSLib.sol) (`withdrawUserWhoNotOptedForLiq`)
and [`src/Core_logic/CDS.sol`](src/Core_logic/CDS.sol) (`withdraw`).

## Exploit walkthrough (real numbers)

1. CDS depositor #1 deposits **4,000 USDT**; depositor #2 deposits **6,000 USDT**
   (aggregate 10,000).
2. A borrower deposits **3 ETH** at $1,000 (creates protocol volume).
3. Price drops to **$900**; CDS depositor #1 withdraws at a loss and receives **3,962 USDa**.
4. `totalCdsDepositedAmount` now reads **6,120** while the only remaining depositor owns
   just **6,000** — an over-counted / stuck **~120 USDa**.

`test/…_exp.sol` asserts the depositor took a loss (`< 4,000e6`) and the aggregate exceeds
the 6,000e6 the remaining depositor owns.

```mermaid
sequenceDiagram
    participant C1 as CDS depositor 1
    participant C2 as CDS depositor 2
    participant B as Borrower
    participant P as CDS pool
    C1->>P: deposit 4000
    C2->>P: deposit 6000
    B->>P: borrow 3 ETH (price 1000 -> 900)
    C1->>P: withdraw at loss -> gets 3962
    Note over P: aggregate = 6120 but only 6000 owned (120 stuck)
```

## Fix

**Lower the CDS deposit aggregates by the whole deposit on a lossy withdrawal.**
`CDS.withdraw` now records the depositor's loss before it overwrites `depositedAmount` with the
loss-adjusted value. After `CDSLib.withdrawUser` it subtracts that loss from
`totalCdsDepositedAmount`, `totalCdsDepositedAmountWithOptionFees` and their omnichain copies,
so the aggregates fall by the full deposit. The loss is kept as a reserve, and
`updateDownsideProtected` uses it first to cover the borrower's downside, so that downside is not
taken from the remaining depositors a second time. The payout is unchanged. Two storage slots are
appended after the last state variable; no existing variable and no external interface changes.

```diff
     BasePriceOracle private oracle; // tokenToPriceFeed
+    // FIX (H-12): [0] this chain's aggregates, [1] the omnichain aggregates
+    uint256[2] private lossReserve; // losses withdrawn depositors left for downside not yet recorded
+    uint256[2] private netDownside; // downside recorded but not yet charged to a withdrawn depositor
 
     // CDS.withdraw
         if (currentValue > cdsDepositDetails.depositedAmount) {
             currentValue = cdsDepositDetails.depositedAmount;
         }
+        uint256 lossOnDeposit = cdsDepositDetails.depositedAmount - currentValue; // FIX (H-12): before the overwrite
         cdsDepositDetails.depositedAmount = currentValue;
         ...
         totalCdsDepositedAmount = withdrawResult.totalCdsDepositedAmount;
         totalCdsDepositedAmountWithOptionFees = withdrawResult
             .totalCdsDepositedAmountWithOptionFees;
+        // FIX (H-12): CDSLib deducted only the loss-adjusted deposit. The part of the loss that no
+        // recorded downside accounts for leaves the aggregates too (they fall by the whole deposit)
+        // and is kept to pay that downside when the borrower's withdrawal records it.
+        uint256 lossLocal = _chargeLoss(lossOnDeposit, 0);
+        totalCdsDepositedAmount -= lossLocal;
+        totalCdsDepositedAmountWithOptionFees -= lossLocal;
+        uint256 lossOmni = _chargeLoss(lossOnDeposit, 1);
+        withdrawResult.omniChainData.totalCdsDepositedAmount -= lossOmni;
+        withdrawResult.omniChainData.totalCdsDepositedAmountWithOptionFees -= lossOmni;
 
     function updateDownsideProtected(uint128 downsideProtectedAmount) external {
-        downsideProtected += downsideProtectedAmount;
+        downsideProtected += _recordDownside(downsideProtectedAmount, 0); // FIX (H-12): reserve first
+        // FIX (H-12): same for the omnichain downside that BorrowLib.withdraw has just recorded
+        uint256 fromReserve = downsideProtectedAmount - _recordDownside(downsideProtectedAmount, 1);
+        if (fromReserve > 0) {
+            IGlobalVariables.OmniChainData memory omniChainData = globalVariables.getOmniChainData();
+            omniChainData.downsideProtected -= fromReserve;
+            globalVariables.setOmniChainData(omniChainData);
+        }
+    }
+
+    // FIX (H-12): withdrawn depositors' losses pay for new downside first; returns what is left
+    function _recordDownside(uint256 amount, uint256 level) private returns (uint256 rest) {
+        uint256 fromReserve = amount < lossReserve[level] ? amount : lossReserve[level];
+        lossReserve[level] -= fromReserve;
+        rest = amount - fromReserve;
+        netDownside[level] += rest;
     }
 
+    // FIX (H-12): the part of a withdrawal loss not explained by recorded downside; it is reserved
+    function _chargeLoss(uint256 loss, uint256 level) private returns (uint256 uncovered) {
+        uint256 covered = loss < netDownside[level] ? loss : netDownside[level];
+        netDownside[level] -= covered;
+        uncovered = loss - covered;
+        lossReserve[level] += uncovered;
+    }
+
```

**Why it stops the exploit.** Depositor 1 leaves at a price of 900 with a 120 USDT loss and is
paid 3,962.94 USDa (3,880 plus option fees), the same as on the original code. The original code
lowered `totalCdsDepositedAmount` by the loss-adjusted 3,880, so it read 6,120.000001 while the
only remaining depositor owns 6,000. The patched `withdraw` also removes the 120 loss, so the
aggregate (and the omnichain copy) is exactly 6,000. The Playground run ends with a check that
needs the over-count, `require(aggregateAfter > 6000e6)`. On the patched code that check reverts
with `aggregate not corrupted`. When the borrower then withdraws and the CDS covers its 300 USDa
downside, the reserve pays depositor 1's 120 share first, so only 180 is deducted from the 6,000
the remaining depositor holds.

**Provenance.** The fix follows the finding's mitigation
([Sherlock #738](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/738)): make
the sum of the individual CDS deposits equal the total CDS deposited amount. Autonomint confirmed
the issue ("Will Fix"), and the judging thread links the fix as `Autonomint/Blockchain` PR 15.
That repository is private, so the shipped code could not be read and this patch is not claimed
to be it. The code is ours. Subtracting the loss alone would not be enough: the loss is the
depositor's share of the borrower's downside, which the protocol deducts from the aggregates
again when the borrower withdraws. The remaining depositor could then no longer withdraw, the
underflow the finding describes in step 6 of its attack path. That is why the deducted loss is
kept as a reserve for that downside. A loss that is already covered by recorded downside is not
deducted twice. `CDS` is one of the core contracts, so it may correct the omnichain
`downsideProtected` through `setOmniChainData`. `CDSLib` is a linked library that the Playground
deploys in advance, so the change is made in `CDS.withdraw` of the `CDSTest` copy that the PoC
deploys. The patched copies live under `patch/src/`, so their relative imports are re-pointed at
the original sources (`../src/...` and `../interface/...` become root-relative `src/...` paths).
Those import lines change no code. In the patched copy of the PoC, the only import that changes
target is `CDSTest`, which now resolves to the patched contract.

**Verified with Foundry.** The patched contract is
[patch/src/src/TestContracts/CopyCDS.sol](patch/src/src/TestContracts/CopyCDS.sol), and the
patched copy of the PoC that deploys it is
[patch/src/test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when.sol](patch/src/test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when.sol).
[test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when_patch.sol](test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testTotalCdsDepositedDesyncOnLossyWithdraw` (control, original code) | PASS: depositor 1 gets 3,962.94 USDa; the aggregate reads 6,120.000001 while 6,000 remains deposited |
| `test_vulnerable_aggregateOvercounted` (control, the Playground `Exploit` on the original code) | PASS: the same 3,962.94 USDa and 6,120.000001 aggregate |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `aggregate not corrupted` |
| `test_patched_lossyWithdrawLeavesExactAggregate` (the harm) | PASS: the payout is unchanged at 3,962.94 USDa; `totalCdsDepositedAmount` and the omnichain total are exactly 6,000 |
| `test_patched_depositorsExitAndAggregateReturnsToZero` (honest exit, no price move) | PASS: the depositors get 4,000 and 6,000 back (less 1 wei each); every aggregate ends at 0 |
| `test_patched_downsideAfterLossyWithdrawUsesTheReserve` (borrower withdraws afterwards) | PASS: of the 300 USDa downside, 120 comes from the reserve; the pool net of pending downside is 5,820 here and in the omnichain data |
| `test_patched_downsideBeforeWithdrawalsStillAddsUp` (downside recorded first) | PASS: both depositors withdraw at 900 (3,962.94 and 5,944.41 USDa); every aggregate ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `withdraw` call, where the
patched `CDS.withdraw` now removes the whole deposit from the aggregate. `CDSTest` has no source
view on this page, so the change itself is in the "View the fix" dialog.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when_exp -vvvvv
```
