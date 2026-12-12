# Lend V2: incorrect LEND reward distribution for cross-chain borrows

> **Vulnerability classes:** vuln/theft · vuln/logic · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the reward-sizing calc of `distributeBorrowerLend` plus `borrowWithInterest` / `borrowWithInterestSame` are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/669 -->

## Root cause

In [`Lend-V2/src/LayerZero/LendStorage.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/LendStorage.sol#L365-L368), `distributeBorrowerLend()` sizes each borrower's LEND reward with `borrowWithInterest()`, which sums `crossChainBorrows` — debt that *originated* on this chain but was executed elsewhere — instead of `crossChainCollaterals`, the borrows actually *executed* on this chain. The vulnerable calculation, reproduced verbatim:

```solidity
uint256 borrowerAmount = div_(
    add_(
@>      borrowWithInterest(borrower, lToken),
        borrowWithInterestSame(borrower, lToken)
    ),
    Exp({ mantissa: LTokenInterface(lToken).borrowIndex() })
);
```

`borrowWithInterest()` returns the sum of the user's `crossChainBorrows` for the token — borrows that were *initiated* here but drew liquidity on another chain. The value the reward should track is the borrower's debt *executed on this chain*, recorded in `crossChainCollaterals`. Worse, `borrowWithInterest()`'s collateral branch only credits an entry when `destEid == currentEid && srcEid == currentEid`, which is impossible for a genuine cross-chain borrow (`srcEid != destEid`). So a real on-chain borrower is sized at 0 and accrues no LEND, while a user who merely originated a borrow here — and executed it elsewhere — is credited the full amount.

## Why it's exploitable here

Following the finding with the synthetic's numbers (borrow-state index advanced `1e36 → 2e36`, i.e. one LEND per borrowed token; `20,000` LEND in the pool):

1. **Alice** is a genuine borrower whose loan was *executed on this chain* using cross-chain collateral — recorded in `crossChainCollaterals` (`srcEid = 2`, `destEid = 1`, `principle = 10,000`).
2. **Bob** only *originated* a borrow here that was executed on the other chain — recorded in `crossChainBorrows` (`srcEid = 1`, `destEid = 2`, `principle = 10,000`).
3. `distributeBorrowerLend(Alice)`: `borrowWithInterest` walks her collaterals but only counts an entry when `destEid == currentEid && srcEid == currentEid` — impossible for a real cross-chain borrow — so it returns `0` and Alice accrues **0 LEND**.
4. `distributeBorrowerLend(Bob)`: `borrowWithInterest` walks his `crossChainBorrows`, matches `srcEid == currentEid`, and returns his full `10,000` → Bob accrues **10,000 LEND**.
5. Bob claims `10,000` LEND he never earned on this chain; Alice, the real borrower, claims nothing. The reward pool is siphoned to the wrong party.

## Attack path

```mermaid
flowchart TD
  S0["Reward math drops 1e18 scale"]
  S1["Scale reward index by scalar"]
  S2["Divide accrued LEND per unit"]
  S3["Resolve market's underlying token"]
  S4["Seed first-time borrower index"]
  H["Non-borrower drains LEND pool; real borrower accrues 0"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L51** — Reward math drops 1e18 scale: The verbatim ExponentialNoError math the LEND distribution relies on truncates a fixed-point value by dividing out the 1e18 scale.
2. **L97** — Scale reward index by scalar: mul_ multiplies a fixed-point Exp by a raw scalar, one of the verbatim Compound helpers the LEND reward index arithmetic is built from.
3. **L138** — Divide accrued LEND per unit: div_ scales a Double index down by a scalar, producing the per-unit LEND accrued that distributeBorrowerLend multiplies by each borrow.
4. **L229** — Resolve market's underlying token: borrowWithInterest reads lTokenToUnderlying to get the token key it uses to look up the borrower's cross-chain borrow and collateral records.
5. **L274** — Seed first-time borrower index: On a borrower's first distribution the index is seeded to LEND_INITIAL_INDEX, so the full accrued LEND delta applies to whatever borrow amount is computed.
6. **L286** — Reward sized from wrong borrows: Root cause: borrowWithInterest sizes the reward from crossChainBorrows (debt originated here, executed elsewhere), not those executed here, so real borrowers accrue 0.
7. **L311** — Loop credits the non-borrower: borrowWithInterest loops Bob's crossChainBorrows, matches srcEid to this chain, and returns his full 10,000-token borrow, so the non-borrower is rewarded.

## Fix

**Size LEND borrow rewards from the borrows executed on this chain.** `distributeBorrowerLend()`
now adds a new view, `borrowWithInterestExecutedHere()`, to the same-chain balance instead of
`borrowWithInterest()`. The new view sums the borrower's `crossChainCollaterals` records whose
`destEid` is this chain (borrows executed here, collateral elsewhere); `crossChainBorrows` (debt
originated here, executed elsewhere) is no longer read for rewards. `borrowWithInterest()` itself,
the storage layout and every existing function signature are unchanged.

```diff
         uint256 borrowerAmount = div_(
             add_(
-                borrowWithInterest(borrower, lToken), // @> VULN: sums crossChainBorrows (borrows ORIGINATED here) not crossChainCollaterals (borrows EXECUTED here) — real borrowers get 0, non-borrowers get rewarded
+                borrowWithInterestExecutedHere(borrower, lToken), // FIX: size the reward from borrows EXECUTED here (crossChainCollaterals), not crossChainBorrows
                 borrowWithInterestSame(borrower, lToken)
             ),
             Exp({mantissa: LTokenInterface(lToken).borrowIndex()})
 
             ? (borrowBalance[borrower][_lToken].amount * uint256(LTokenInterface(_lToken).borrowIndex())) / borrowIndex
             : 0;
         return borrowBalanceSameChain;
+    }
+
+    // FIX: cross-chain borrows EXECUTED on this chain (collateral on another chain).
+    // crossChainBorrows (debt originated here, executed elsewhere) is left out.
+    function borrowWithInterestExecutedHere(address borrower, address _lToken) public view returns (uint256) {
+        address _token = lTokenToUnderlying[_lToken];
+        uint256 borrowedAmount;
+
+        Borrow[] memory collaterals = crossChainCollaterals[borrower][_token];
+        for (uint256 i = 0; i < collaterals.length; i++) {
+            if (collaterals[i].destEid == currentEid) {
+                borrowedAmount +=
+                    (collaterals[i].principle * LTokenInterface(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
+            }
+        }
+        return borrowedAmount;
     }
 }
```

**Why it stops the exploit.** The attack relies on `distributeBorrowerLend()` reading Bob's
`crossChainBorrows` entry (originated here, executed on chain 2) and skipping Alice's
`crossChainCollaterals` entry (`srcEid 2`, `destEid 1`), which the old collateral branch only
counted when `srcEid` was also this chain. With the fix Alice's 10,000 borrow counts and Bob has
nothing executed here: at the run's index delta of one LEND per borrowed token Alice accrues
10,000 LEND and Bob 0. The PoC's own harm check `require(aliceLend == 0)` therefore reverts with
`real borrower unexpectedly rewarded`, the run rolls back, and the distributor keeps all 20,000
LEND. Run outside the PoC's check, the same distribution pays Alice 10,000 and Bob 0.

**Provenance.** The fix follows the finding's Mitigation
([Sherlock H-12, issue #669](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/669)):
add a function that aggregates `crossChainCollaterals` for this chain and use only borrows
executed here, excluding `crossChainBorrows`. The sponsor confirmed the issue and Sherlock links a
fix commit (`tenfinance/Lend-V2@c01cbec`), but that repository is not public, so the shipped code
could not be checked; this patch implements the recommendation. `borrowWithInterest()` is left as
it is because the protocol also uses it for debt and liquidity.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows.sol](patch/src/test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows.sol);
[test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows_patch.sol](test/58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testFinding58381` (control, original code) | PASS: Alice (real borrower) 0 LEND, Bob (non-borrower) 10,000 LEND |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `real borrower unexpectedly rewarded`; attacker 0 LEND, pool keeps 20,000; the same distribution then pays Alice 10,000 and Bob 0 |
| `test_patched_rewardsTrackBorrowsExecutedHere` (functionality) | PASS: two borrows executed here (1,000 + 500 at 2x interest) accrue 2,000 LEND; a record executed on another chain and debt executed elsewhere accrue 0; `borrowWithInterest()` still returns 4,000 for the debt view; a repeat distribution at the same index adds nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line where the reward is now
sized from `borrowWithInterestExecutedHere()`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58381-lend-incorrect-lend-reward-distribution-for-cross-chain-borrows_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **the real on-chain borrower (Alice) accrues 0 LEND while the non-borrower (Bob) is credited the full 10,000 and drains the reward pool**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
