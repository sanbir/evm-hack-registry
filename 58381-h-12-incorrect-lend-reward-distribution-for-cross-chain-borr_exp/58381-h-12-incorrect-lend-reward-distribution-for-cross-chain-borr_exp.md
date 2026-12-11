# LEND: cross-chain borrows pay the wrong user 10000 LEND

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice, who borrowed 10000 on this chain, gets 0 LEND. Bob, who did not, is minted 10000 LEND |
| **Vulnerable contract** | `LendStorage.distributeBorrowerLend` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (Bob) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reward base reads the wrong cross-chain mapping |

## TL;DR

`distributeBorrowerLend` sets `borrowerAmount` from `borrowWithInterest`. That helper sums `crossChainBorrows` (debt originated on this chain, executed elsewhere) and skips real `crossChainCollaterals` (debt executed here). Bob is paid 10000 LEND. Alice is paid 0.

## The vulnerable code

```solidity
uint256 borrowerAmount = div_(add_(borrowWithInterest(borrower, lToken_), borrowWithInterestSame(borrower, lToken_)), Exp({mantissa: LToken(lToken_).borrowIndex()})); // @> VULN: borrowWithInterest counts crossChainBorrows and ignores borrows executed on this chain
```

`borrowWithInterest` enters the `borrows.length > 0` branch and never looks at collaterals. The collateral branch itself also requires `srcEid == destEid == currentEid`, which a real cross-chain collateral row does not satisfy.

## Root cause

The reward base is "where the borrow record was created" rather than "where the cash was borrowed".

## Preconditions

- Bob has a `crossChainBorrows` row of 10000 with `srcEid` equal to this chain.
- Alice has a `crossChainCollaterals` row of 10000 with `destEid` equal to this chain and a different `srcEid`.
- The borrow-side LEND index moves from `1e36` to `2e36`. Both notionals use borrow index `1e18`.

## Attack walkthrough

1. Record Bob's originated-here borrow and Alice's executed-here borrow.
2. Distribute to Bob. `borrowerAmount` is 10000e18 and accrual is 10000e18.
3. Distribute to Alice. `borrowerAmount` is 0.
4. Bob claims 10000 LEND.

## Diagrams

```mermaid
flowchart TD
    A["Bob crossChainBorrows 10000"] --> C["distributeBorrowerLend"]
    B["Alice crossChainCollaterals 10000"] --> C
    C --> D["VULN borrowWithInterest reads only crossChainBorrows"]
    D --> E["Bob accrued 10000 LEND"]
    D --> F["Alice accrued 0"]
    E --> G["claim mints 10000 LEND to Bob"]
```

## Impact

LEND emissions on this chain are paid to users whose debt was executed elsewhere, and withheld from users whose debt was executed here. In this distribution that is a 10000 LEND misallocation.

## Remediation

Size `borrowerAmount` from borrows executed on this chain (`crossChainCollaterals` plus same-chain debt) and exclude `crossChainBorrows`.

## Fix

**Size borrower LEND rewards from the debt executed on this chain.** `distributeBorrowerLend` now
adds a new view, `borrowWithInterestExecutedHere`, to same-chain debt instead of
`borrowWithInterest`. The new view sums the `crossChainCollaterals` rows whose `destEid` is this
chain, which are the cross-chain borrows this chain's pool actually lent. `borrowWithInterest` is
left as it is, since Lend-V2's liquidity and liquidation code still uses it. Storage layout and the existing interface
are unchanged.

```diff
         Double memory deltaIndex = Double({mantissa: sub_(borrowIndex, borrowerIndex)});
-        uint256 borrowerAmount = div_(add_(borrowWithInterest(borrower, lToken_), borrowWithInterestSame(borrower, lToken_)), Exp({mantissa: LToken(lToken_).borrowIndex()})); // @> VULN: borrowWithInterest counts crossChainBorrows and ignores borrows executed on this chain
+        uint256 borrowerAmount = div_(add_(borrowWithInterestExecutedHere(borrower, lToken_), borrowWithInterestSame(borrower, lToken_)), Exp({mantissa: LToken(lToken_).borrowIndex()})); // FIX: reward base is debt executed on this chain, not crossChainBorrows
         uint256 borrowerDelta = mul_(borrowerAmount, deltaIndex);
         lendAccrued[borrower] = add_(lendAccrued[borrower], borrowerDelta); // STORY: accrue
     }
@@
+
+    // FIX: cross-chain borrows executed on this chain are the crossChainCollaterals rows with destEid == here
+    function borrowWithInterestExecutedHere(address borrower, address _lToken) public view returns (uint256 borrowedAmount) {
+        Borrow[] memory collaterals = crossChainCollaterals[borrower][lTokenToUnderlying[_lToken]];
+        for (uint256 i = 0; i < collaterals.length; i++) {
+            if (collaterals[i].destEid == CURRENT_EID) {
+                borrowedAmount += (collaterals[i].principle * LToken(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
+            }
+        }
+    }
 }
```

**Why it stops the exploit.** Bob's only position on this chain is a `crossChainBorrows` row for a
borrow executed on chain 2, so his borrower amount is now 0 and the index move from 1e36 to 2e36
accrues him nothing. Alice's `crossChainCollaterals` row has `destEid` 1, so her amount is
10000e18 and she accrues the 10000 LEND. Bob's claim mints 0, the Exploit's own
`require(bobLend == 10000e18, "bob")` fails, and `run()` reverts with `bob`.

**Provenance.** Sherlock issue #669 recommends a new helper that aggregates `crossChainCollaterals`
for borrows executed on this chain, and using only that (with same-chain debt) in
`distributeBorrowerLend`, without `crossChainBorrows`. LEND confirmed the issue, and Sherlock lists
fix commit `tenfinance/Lend-V2@c01cbec`. That repository is private (GitHub returns 404), so the
shipped code could not be checked, and the patch implements the recommendation. The helper counts
every row with `destEid` equal to this chain, whatever its `srcEid`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr.sol](patch/src/test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr.sol);
[test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr_patch.sol](test/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bob_is_paid_and_alice_is_not` (control, original code) | PASS: Bob is minted 10000 LEND, Alice accrues 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob`; Bob holds and has accrued 0 LEND |
| `test_patched_rewardsFollowDebtExecutedHere` (functionality) | PASS: Bob accrues 0, Alice accrues and claims 10000 LEND; `borrowWithInterest` still returns Bob's 10000 |
| `test_patched_executedHereSumsOnlyThisChain` (functionality) | PASS: rows of 3000 and 2000 executed here are summed, a 5000 row executed on chain 3 is skipped; accrual on 5000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `borrowerAmount` line, which now
returns 0 for Bob.

## How to reproduce

```bash
cd 58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58381-h-12-incorrect-lend-reward-distribution-for-cross-chain-borr.md
- Sherlock issue 669: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/669
- Blamed function: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/LendStorage.sol#L365
- Taxonomy: genome reward-accounting, reward-calculation, variant, math-is-safe, fix-arithmetic. Tags severity/high, sector/lending, sector/bridge, sector/stable, platform/sherlock.

