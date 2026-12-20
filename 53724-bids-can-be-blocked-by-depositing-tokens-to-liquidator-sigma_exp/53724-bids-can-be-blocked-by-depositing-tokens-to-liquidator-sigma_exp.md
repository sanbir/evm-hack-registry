# Derive: wrapped deposit blocks a 5000 bid

> **Vulnerability classes:** vuln/logic/missing-check · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma.md -->
<!-- date: 2023-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Derive |
| **Finding** | Sigma Prime, AuditVault 53724 |
| **Vulnerable code** | `WrappedERC20.deposit` |
| **Harm** | Wrapping 1 token onto the bidder makes the 5000 bid revert. The unbid auction books 5000 of bad debt. The fixed deposit requires approval and the bid collects 5000. |
| **Chain** | local synthetic |

## TL;DR

`deposit` credits a wrapped balance to any recipient. `_ensureBidderCashBalance` then reverts because the bidder is no longer cash-only. The 5000 cash bid does not collect, and settlement books 5000 of shortfall.

## The vulnerable code

```solidity
    // @> VULN: this wrapped balance is credited to any recipient, with no approval
    mapping(address => uint256) public balanceOf;
```

## Root cause

Options transfers were gated on recipient approval. Wrapped ERC20 deposits were not, so anyone can plant a non-cash balance on a bidder.

## Preconditions

The bidder has 5000 cash approved and is about to bid. The attacker can wrap 1 unit of underlying onto that same account.

## Attack walkthrough

1. Wrap 1 of underlying onto the bidder. See [output.txt](output.txt).
2. `balanceOf` the bidder becomes 1.
3. The bidder calls `bid` for 5000.
4. `_ensureBidderCashBalance` reverts.
5. `cashCollected` stays 0.
6. `settleUnbid` books 5000. The fixed deposit reverts without approval, and the bid collects 5000.

## Diagrams

```mermaid
flowchart TD
    A["Wrap 1 onto the bidder"] --> B["Bidder is no longer cash only"]
    B["Bidder is no longer cash only"] --> C["bid of 5000 reverts"]
    C["bid of 5000 reverts"] --> D["No cash is collected"]
    D["No cash is collected"] --> E["5000 bad debt is booked"]
```

## Impact

The shortfall of 5000 is not covered by the bid. The fixed wrapper rejects the unapproved deposit and the bid pulls 5000 cash.

## Remediation

Require the recipient to have approved wrapped deposits before crediting `balanceOf`.

## Fix

**Require recipient approval before crediting a wrapped deposit.** `deposit` now always checks `approvedRecipient[recipient]` before pulling the underlying or incrementing `balanceOf`. Storage layout and the external interface stay the same; `approveDeposit` is still how a recipient opts in. Sigma Prime recommended extending the approval system to wrapped token deposits ([DRV2-01](https://github.com/sigp/public-audits/blob/master/reports/derive/review-round2.pdf)). Derive closed the finding without shipping that change.

```diff
     function deposit(address recipient, uint256 amount) external {
-        if (needApproval) {
-            require(approvedRecipient[recipient], "approval");
-        }
+        // FIX: require the recipient's approval on every wrapped deposit
+        require(approvedRecipient[recipient], "approval");
+        // needApproval no longer skips this check
         require(underlying.transferFrom(msg.sender, address(this), amount), "pull");
         balanceOf[recipient] += amount;
     }
```

**Why it stops the exploit.** The attack wraps 1 of underlying onto the bidder with no recipient approval. The patched `deposit` reverts with `approval` on that call, so `balanceOf` stays 0, the 5000 cash bid is never blocked, and `settleUnbid` never books the shortfall. A recipient who called `approveDeposit(true)` can still be credited, and a cash-only bidder can still bid 5000.

**Provenance.** The recommendation is from Sigma Prime's Derive Round 2 report (DRV2-01). The team closed the issue, arguing that wrapper contracts can create a fresh cash-only account and bid in one transaction. Current `WrappedERC20Asset.deposit` still credits any `recipientAccount`, and `SubAccounts.assetAdjustment` still ignores the `needAllowance` flag that `_transferAsset` honours. This patch applies the recommendation to the PoC's `WrappedERC20`, using the `approvedRecipient` mapping the reduction already has.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma.sol](patch/src/test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma.sol); [test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma_patch.sol](test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrapped_deposit_blocks_the_bid_and_books_5000` (control, original code) | PASS: wrap of 1 blocks the bid; uncovered 5000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `approval`; wrapped balance 0; a later cash-only bid collects 5000e18 |
| `test_patched_approvedDepositAndBidStillWork` (functionality) | PASS: approved deposit credits 1e18; a cash-only bidder collects 5000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed wrapper. "Go to the fix" stops on the `approvedRecipient` check that now reverts.

## How to reproduce

```bash
cd 53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma_exp
forge test -vv
```
