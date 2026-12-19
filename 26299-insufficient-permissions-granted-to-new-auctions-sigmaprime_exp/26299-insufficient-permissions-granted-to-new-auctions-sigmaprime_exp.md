# Term Finance: a reopened auction never receives AUCTION_LOCKER, so 4,000 collateral stays locked

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dos/frozen-funds

> **Reproduction:** local synthetic, no fork. `reopenToNewAuction` links the new auction and does not grant `AUCTION_LOCKER`. A 4,000 collateral bid cannot be settled or refunded. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 4,000 collateral is stuck in the new auction |
| **Protocol** | Term Finance — `TermRepoCollateralManager.reopenToNewAuction` |
| **Vulnerable code** | the new auction is stored and `AUCTION_LOCKER` is not granted |
| **Bug class** | Missing role on a reopened auction |
| **Finding** | Sigma Prime, Term Finance contracts, April 2023 · TRM-10 |
| **Report** | [sigp/public-audits term1 review](https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf) |

## Root cause

`auctionLockCollateral` and `auctionUnlockCollateral` are `onlyRole(AUCTION_LOCKER)`. The initial pairing grants that role to the auction. `reopenToNewAuction` replaces the auction and, in the audited code, does not:

```solidity
function reopenToNewAuction(address auction) external onlyRole(DEFAULT_ADMIN_ROLE) {
    // @> VULN: the new auction is linked and never receives AUCTION_LOCKER
    currentAuction = auction;
}
```

A bidder can still escrow collateral in the new auction contract. Completing the auction calls `auctionLockCollateral`. Refunding calls `auctionUnlockCollateral`. Both revert with `missing role`. The 4,000 collateral has no exit.

## Attack path

```mermaid
flowchart TD
    A["Admin calls reopenToNewAuction on the new auction"] --> B["Auction address is stored and AUCTION_LOCKER is not granted"]
    B --> C["Bidder escrows 4,000 collateral in the auction"]
    C --> D["complete calls auctionLockCollateral and reverts"]
    D --> E["refund calls auctionUnlockCollateral and reverts"]
    E --> F["4,000 collateral remains in the auction"]
```

## PoC

```bash
cd 26299-insufficient-permissions-granted-to-new-auctions-sigmaprime_exp
forge test -vv
```

The exploit asserts both calls reverted, `completed` is false, and the auction balance is `4_000 ether`. The control `reopenToNewAuction` grants `AUCTION_LOCKER` before returning. The same bid then completes: the auction balance goes to 0 and the collateral manager holds the 4,000.

## Remediation

Grant the role inside `reopenToNewAuction`, which is what the report recommends:

```solidity
function reopenToNewAuction(address auction) external onlyRole(DEFAULT_ADMIN_ROLE) {
    currentAuction = auction;
    hasRole[AUCTION_LOCKER][auction] = true;
}
```

Sigma Prime records the fix in PR 759.

## Fix

**Grant AUCTION_LOCKER when a new auction is linked.** `reopenToNewAuction` still stores `currentAuction` and still allows only `DEFAULT_ADMIN_ROLE`. It now also sets `hasRole[AUCTION_LOCKER][auction]`. Storage layout and the external interface are unchanged. `CollateralManagerFixed` is left as it was.

```diff
    function reopenToNewAuction(address auction) external onlyRole(DEFAULT_ADMIN_ROLE) {
-        // @> VULN: the new auction is linked and never receives AUCTION_LOCKER
-        currentAuction = auction;
+        currentAuction = auction; hasRole[AUCTION_LOCKER][auction] = true;
    }
```

**Why it stops the exploit.** The admin still reopens onto the new auction and a bidder still escrows 4,000 COLL. `complete()` calls `auctionLockCollateral`, which is `onlyRole(AUCTION_LOCKER)`. The new auction now holds that role, so the call passes, the 4,000 moves to the collateral manager, and `completed` becomes true. `refund()` would pass the same check. The run then requires that `complete()` reverted (`require(completeReverted, "complete succeeded")`). That check fails, the whole run rolls back, and no auction is left holding 4,000 COLL.

**Provenance.** This is the grant Term Finance shipped in [`TermRepoCollateralManager.reopenToNewAuction`](https://github.com/term-finance/term-finance-contracts/blob/main/contracts/TermRepoCollateralManager.sol): `_grantRole(AUCTION_LOCKER, address(termAuctionGroup.auction))`. Sigma Prime TRM-10 recommends that call and records the resolution as PR 759. The shipped function also grants the bid locker and later uses `INITIALIZER_ROLE`. This synthetic has no `TermAuctionGroup`, AccessControl, or bid locker, and its admin is `DEFAULT_ADMIN_ROLE`, so the grant is the mapping write `CollateralManagerFixed` already uses. The two writes share one line because, under this folder's via-IR build, a separate grant statement's `SSTORE` is attributed to the whole contract and the playground cannot stop on it. The zero-address case is unchanged: the role is set for whatever auction address is passed.

**Verified with Foundry.** The patched copy is [patch/src/test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime.sol](patch/src/test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime.sol). [test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime_patch.sol](test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime_patch.sol) runs the same `Exploit` against it.

```bash
cd 26299-insufficient-permissions-granted-to-new-auctions-sigmaprime_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_4000_collateral_stuck` (control, original code) | PASS: `complete` and `refund` reverted, the auction holds 4,000 COLL, `completed` is false |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `complete succeeded`; `stuck` is 0; the token, manager, and auction are rolled back |
| `test_patched_reopenedAuctionCanSettleOrRefund` (functionality) | PASS: a reopened auction settles 4,000 into the manager; a later reopen refunds 4,000 to the bidder; a caller without the role still reverts `missing role` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed manager. "Go to the fix" stops on the `reopenToNewAuction` line that stores the auction and sets `AUCTION_LOCKER`.

## References

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime.md
- Report: https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf
