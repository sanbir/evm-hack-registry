# BMX — transferring an LP NFT pays accrued rewards to the buyer

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-state-transition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s_exp.sol](test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **1,000 BMX** accrued by the old LP is paid to the buyer, and nothing is left to claim |
| **Protocol** | BMX Deli Swap, DeliHook v4 position transfer |
| **Vulnerable code** | `notifyUnsubscribeWithContext` calls `_claimRewards(posKey, ownerAddr)` after `ownerOf` has changed |
| **Bug class** | Reward recipient is the post-transfer NFT owner |
| **Finding** | Sherlock (0x73696d616f) — BMX Deli Swap, September 2025 · id 62813, H-6 |
| **Report** | [Judging issue 184](https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging/issues/184) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.md) |
| **Status** | Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`transferFrom` writes the new NFT owner and then unsubscribes. Unsubscribe reads `ownerOf`, which is already the buyer, and `_claimRewards` sends the position's accrued BMX to that address.

With **N = 1,000 BMX** accrued:

- The old LP's balance stays **0**. They no longer hold the NFT or the rewards.
- The buyer receives **1,000 BMX** inside the transfer.
- The position accrual is cleared, so a later claim returns **0**. The 1,000 BMX is no longer claimable.

## The vulnerable code

```solidity
function transferFrom(address from, address to, uint256 id) public {
    ownerOf[id] = to; // ownership first
    if (hasSubscriber[id]) _unsubscribe(id);
}

function _unsubscribe(uint256 id) internal {
    address owner = ownerOf[id]; // already the buyer
    gauge.notifyUnsubscribeWithContext(posKey, 0, 0, owner, 0, 0, 0);
}

function notifyUnsubscribeWithContext(bytes32 posKey, bytes32, int24, address ownerAddr, int24, int24, uint128) external {
    _claimRewards(posKey, ownerAddr); // @> VULN: pays the post-transfer owner
}
```

`_claimRewards` does `amount = positionRewards[posKey].claim()` and `BMX.transfer(recipient, amount)`.

The fix pays `subscriber[posKey]`, the LP recorded when the position was opened, and ignores `ownerAddr`.

## Root cause

The reward recipient is the current NFT owner. The transfer updates that owner before the claim, so the buyer is paid for rewards the seller accrued. Removing the position afterwards leaves a claimable balance of zero.

## Preconditions

- The old LP holds a subscribed position with **1,000 BMX** accrued and the gauge funded for that amount.
- The LP transfers the position NFT to a buyer.

## Attack walkthrough

1. Fund the gauge with 1,000 BMX and subscribe the position to the old LP.
2. Sell the NFT. `ownerOf` becomes the buyer, then unsubscribe reads that address.
3. `_claimRewards` transfers 1,000 BMX to the buyer and zeroes the accrual.
4. The old LP's BMX balance is 0. The buyer's balance is 1,000. `accrued` is 0, so the buyer cannot claim anything further.

Control: the same transfer still gives the NFT to the buyer, but the gauge pays the recorded subscriber. The old LP receives **1,000 BMX**. The buyer receives **0**.

## Diagrams

```mermaid
flowchart TD
  A["Old LP has 1000 BMX accrued on the position"] --> B["transferFrom writes the buyer as ownerOf"]
  B --> C["Unsubscribe reads ownerOf and gets the buyer"]
  C --> D["_claimRewards sends 1000 BMX to the buyer"]
  D --> E["Accrual is cleared so a later claim returns 0"]
  E --> F["Old LP holds 0 and the buyer holds 1000"]
```

## Impact

The old LP loses **1,000 BMX** of accrued rewards on a transfer. The buyer is paid that amount even though they did not accrue it. After the transfer the position has nothing left to claim.

## Remediation

Checkpoint on transfer to the subscriber recorded when the position was opened, and pass that address to `_claimRewards` instead of the post-transfer `ownerOf`.

## Fix

**Pay the unsubscribe claim to the LP recorded at subscribe, not the post-transfer owner.**
`notifyUnsubscribeWithContext` claims to `subscriber[posKey]`, the LP stored when the position
was subscribed, instead of the `ownerAddr` the position manager passes in. The position manager,
the storage layout and the interface are unchanged: `ownerAddr` is still accepted and now unused.

```diff
         tickLower;
         tickUpper;
         liquidity;
-        _claimRewards(posKey, ownerAddr);
+        _claimRewards(posKey, subscriber[posKey]); // FIX: pay the LP recorded at subscribe, not ownerAddr
         delete subscriber[posKey];
     }
 
     function _claimRewards(bytes32 posKey, address recipient) internal returns (uint256 amount) {
         amount = positionRewards[posKey].claim();
 
         if (amount > 0) {
-            // @> VULN: recipient is the NFT owner after transferFrom, so the buyer is paid
+            // recipient is the subscriber recorded at subscribe, never the post-transfer owner
             BMX.transfer(recipient, amount);
         }
     }
```

**Why it stops the exploit.** `transferFrom` still writes the buyer into `ownerOf` before it
unsubscribes, and the gauge is still told the buyer is the owner. The recipient no longer comes
from that value: `subscriber[posKey]` is the old LP, so the 1,000 BMX accrued on the position is
paid to the old LP and the buyer receives 0. The run's own check that the old LP was left with
nothing (`require(oldBalance == 0, "old LP still holds rewards")`) reverts and the whole run is
rolled back. Replaying the same steps on the patched gauge, the sale leaves the old LP with
1,000 BMX, the buyer with the NFT and 0 BMX, and the gauge with 0 BMX and nothing accrued.

**Provenance.** The finding recommends paying the position owner recorded at subscription. BMX
wrote exactly that for this issue in
[PR #26](https://github.com/useboardwalk/deli-swap-contracts/pull/26) ("fix: auto-claim BMX
rewards on unsub to stored owner": `_claimRewards(posKey, positionOwner[posKey])`, with the
`ownerAddr` parameter removed), then closed it unmerged with the comment that
[PR #30](https://github.com/useboardwalk/deli-swap-contracts/pull/30) overwrites it. PR #30,
the fix for the unsubscribe gas-limit issue, removed the claim from unsubscribe altogether: the
shipped `DailyEpochGauge` forfeits a position's unclaimed rewards on unsubscribe, so LPs must
claim before they transfer. This model has no claim-before-transfer path, so the shipped
forfeit would leave the old LP's 1,000 BMX stranded in the gauge, the loss the finding is about.
The patch applies the PR #26 fix instead; `subscriber[posKey]` is this model's `positionOwner`.
Unlike PR #26 it keeps the `ownerAddr` parameter, so the interface and line numbers do not change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.sol](patch/src/test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.sol);
[test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s_patch.sol](test/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_buyer_takes_the_lp_rewards` (control, original code) | PASS: buyer paid 1,000 BMX, old LP holds 0, nothing left to claim |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `old LP still holds rewards`; replayed sale pays the old LP 1,000 BMX and the buyer 0 |
| `test_patched_eachOwnerIsPaidItsOwnRewards` (functionality) | PASS: first LP paid its 1,000 BMX on sale; the buyer subscribes, accrues 500 BMX and is paid its own 500 when it sells on; an unsubscribed transfer pays nobody |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the claim that now pays the recorded
subscriber instead of the buyer.

## Sources

- [AuditVault finding 62813](https://github.com/Auditware/AuditVault/blob/main/findings/62813-h-6-reward-token-loss-for-lps-during-nft-position-transfer-s.md)
- [Sherlock judging issue 184](https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging/issues/184)
- Root cause: [DailyEpochGauge.sol L706](https://github.com/sherlock-audit/2025-09-bmx-deli-swap/blob/main/deli-swap-contracts/src/DailyEpochGauge.sol#L706-L707)

### Taxonomy

- `severity/high`
