# Lend V2: `_handleBorrowCrossChainRequest` distributes LEND on an already-inflated balance

> **Vulnerability classes:** vuln/logic · vuln/accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `_handleBorrowCrossChainRequest` ordering is reproduced **verbatim** (marked `@>`) alongside the verbatim `distributeBorrowerLend` / `borrowWithInterest` reward accounting, with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/773 -->

## Root cause

In [`Lend-V2/src/LayerZero/CrossChainRouter.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L581-L660), `_handleBorrowCrossChainRequest` first **updates** the borrower's `crossChainCollaterals` entry — adding `payload.amount` to `principle` — and only **afterwards** calls `distributeBorrowerLend`. But `distributeBorrowerLend` derives the borrower's LEND reward from that very mapping (via `borrowWithInterest`), so distribution runs on the already-inflated balance. The vulnerable ordering, reproduced verbatim:

```solidity
        /**
         * @dev If existing cross-chain collateral, update it. Otherwise, add new collateral.
         */
        if (found) {
            uint256 newPrincipleWithAmount = (userCrossChainCollaterals[index].principle * currentBorrowIndex)
                / userCrossChainCollaterals[index].borrowIndex;

            userCrossChainCollaterals[index].principle = newPrincipleWithAmount + payload.amount;
            userCrossChainCollaterals[index].borrowIndex = currentBorrowIndex;

            lendStorage.updateCrossChainCollateral(
                payload.sender, destUnderlying, index, userCrossChainCollaterals[index]
            );
        } else {
            lendStorage.addCrossChainCollateral(
                payload.sender,
                destUnderlying,
                LendStorage.Borrow({
                    srcEid: srcEid,
                    destEid: currentEid,
                    principle: payload.amount,
                    borrowIndex: currentBorrowIndex,
                    borrowedlToken: payload.destlToken,
                    srcToken: payload.srcToken
                })
            );
        }

        // Track borrowed asset
        lendStorage.addUserBorrowedAsset(payload.sender, payload.destlToken);

        // Distribute LEND rewards on destination chain
@>      lendStorage.distributeBorrowerLend(payload.destlToken, payload.sender);
```

`distributeBorrowerLend` computes `borrowerAmount` from `borrowWithInterest(...) + borrowWithInterestSame(...)` and multiplies it by the elapsed LEND index delta. Because the mapping already contains the newly-borrowed `payload.amount`, the borrower is rewarded LEND for the entire prior index-delta period on funds it received only this instant. The fix is to distribute **first**, then update the mapping.

## Why it's exploitable here

Following the finding, using the reproduction's concrete values (`EXISTING_PRINCIPLE = 1000e18`, `NEW_BORROW = 1000e18`):

1. A borrower already holds a cross-chain collateral position of `1000e18` principle, checkpointed at the LEND index `1e36`; the LEND borrow index has since advanced one full period to `2e36`, so `deltaIndex = 1.0`.
2. A new cross-chain borrow of `1000e18` is handled. The router adds it to `principle` first, so the stored balance becomes `2000e18` **before** any reward is paid.
3. `distributeBorrowerLend` then reads that inflated `2000e18` via `borrowWithInterest` and credits `2000e18 * 1.0 = 2000e18` LEND.
4. Distributing in the correct order (before the update) would credit only `1000e18 * 1.0 = 1000e18` LEND. The borrower is over-credited exactly `1000e18` LEND — the reward on funds borrowed only this instant, for a period it never held them — draining the protocol's LEND reserve.

## Attack path

```mermaid
flowchart TD
  S0["Enter cross-chain borrow handler"]
  S1["Load borrower's existing collateral entries"]
  S2["Find the matching collateral entry"]
  S3["Check collateral covers total borrow"]
  S4["Update collateral before rewards"]
  H["Distribute LEND on inflated balance — 1000e18 over-credit"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xaf38a9c5…`:

1. **L407** — Enter cross-chain borrow handler: The destination-chain handler receives the LayerZero borrow message, accrues interest, and resolves the borrowed lToken's underlying token.
2. **L421** — Load borrower's existing collateral entries: Reads the borrower's existing `crossChainCollaterals` array for this underlying — the very mapping the LEND reward math will read later.
3. **L430** — Find the matching collateral entry: Scans the array for the entry matching this `srcEid` and `srcToken`, setting `found` so the existing position is updated rather than appended.
4. **L443** — Check collateral covers total borrow: Reads the borrower's total borrowed for the collateral-sufficiency `require`, then disburses the freshly requested borrow to the user.
5. **L454** — Update collateral before rewards: The matched entry's `principle` is bumped by `payload.amount`, inflating the stored balance ahead of any LEND reward payout.
6. **L464** — Write inflated principle to mapping: `updateCrossChainCollateral` persists the new principle into `crossChainCollaterals`, so the mapping now holds an amount just received this instant.
7. **L485** — Distribute LEND on inflated balance: Root cause: `distributeBorrowerLend` runs on the just-inflated mapping, so `borrowWithInterest` rewards the new borrow over the prior index delta — over-crediting LEND.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58384-lend-incorrect-distribution-of-lend-tokens-to-users_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: the buggy update-then-distribute order runs the verbatim `distributeBorrowerLend` on the inflated balance and over-credits the borrower `1000e18` LEND versus the correct distribute-then-update order. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Distribute the borrower's LEND before adding the new borrow to the collateral record.** The
existing `lendStorage.distributeBorrowerLend(...)` call moves, unchanged, from the end of
`_handleBorrowCrossChainRequest` to just before the branch that updates or adds the borrower's
`crossChainCollaterals` entry (after the borrow is disbursed). Nothing else changes: the storage
layout, the interface and the update/add logic are as before.

```diff
         // Execute the borrow on destination chain
         CoreRouter(coreRouter).borrowForCrossChain(payload.sender, payload.amount, payload.destlToken, destUnderlying);
+
+        // Distribute LEND rewards on destination chain
+        lendStorage.distributeBorrowerLend(payload.destlToken, payload.sender); // FIX: distribute BEFORE crossChainCollaterals gets payload.amount, so the reward is paid on the pre-borrow balance only
 
         /**
          * @dev If existing cross-chain collateral, update it. Otherwise, add new collateral.
         ...
 
         // Track borrowed asset
         lendStorage.addUserBorrowedAsset(payload.sender, payload.destlToken);
-
-        // Distribute LEND rewards on destination chain
-        lendStorage.distributeBorrowerLend(payload.destlToken, payload.sender); // @> VULN: distribution runs AFTER crossChainCollaterals is updated with payload.amount, so borrowWithInterest reads the inflated balance and over-credits LEND (must distribute BEFORE updating the mapping)
     }
```

**Why it stops the exploit.** The over-credit came from `borrowWithInterest` reading the entry
after `payload.amount` had been added to it. With the fix, `distributeBorrowerLend` reads the
1000e18 principle the borrower held while the LEND index moved from 1e36 to 2e36, credits
1000e18 LEND and checkpoints the borrower at 2e36; only then is the principle raised to 2000e18,
so the new 1000e18 earns LEND from the moment it was borrowed. The attacker accrues 1000e18, the
same as the correct-order reference borrower, so the run's `require(attackerAccrued >
referenceAccrued)` reverts with `no over-distribution`, the run is rolled back and the sink
holds 0 LEND.

**Provenance.** The Sherlock finding ([issue #773](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/773))
recommends distributing LEND first and updating the `crossChainCollaterals` mapping afterwards.
Sherlock's issue thread lists a protocol fix commit (`tenfinance/Lend-V2@8df0853`), but that
repository is not public, so the shipped change could not be checked; the patch implements the
recommendation. Placing the call after the disbursement and before the record update is the
order Lend's same-chain `CoreRouter.borrow` already uses (`distributeBorrowerLend`, then
`updateBorrowBalance`). Because the call now precedes both branches, a first cross-chain borrow
(new entry) is also no longer rewarded for the period before it existed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58384-lend-incorrect-distribution-of-lend-tokens-to-users.sol](patch/src/test/58384-lend-incorrect-distribution-of-lend-tokens-to-users.sol);
[test/58384-lend-incorrect-distribution-of-lend-tokens-to-users_patch.sol](test/58384-lend-incorrect-distribution-of-lend-tokens-to-users_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_incorrectLendDistribution_overCredits` (control, original code) | PASS: attacker accrues 2000e18 LEND vs 1000e18 for the correct order; 1000e18 over-credited to the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no over-distribution`; 0 LEND at the sink; replaying the same borrow on the patched router credits 1000e18 LEND and still records the 2000e18 principle |
| `test_patched_crossChainBorrowStillAccruesLend` (functionality) | PASS: first borrow of 1000e18 earns 0 back-dated LEND; after one more index period a 500e18 borrow credits 1000e18 LEND and the principle becomes 1500e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the `distributeBorrowerLend` call that
now runs before the collateral record is updated.
