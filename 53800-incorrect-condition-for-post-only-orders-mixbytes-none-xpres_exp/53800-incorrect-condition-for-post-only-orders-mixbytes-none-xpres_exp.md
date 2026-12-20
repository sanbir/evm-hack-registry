# XPress Protocol: post_only bids pay a 100 ether aggressive commission

> **Vulnerability classes:** vuln/logic · vuln/defi

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC.
> PoC: [test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp.sol](test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres.md -->
<!-- date: 2024-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 ether of quote paid as an aggressive commission on a passive post_only bid |
| **Protocol** | XPress Protocol |
| **Bug class** | Inverted post_only comparison in placeOrder |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres.md) |
| **Report** | [MixBytes, XPress Protocol OnchainCLOB](https://github.com/mixbytes/audits_public/blob/master/XPress%20Protocol/OnchainCLOB/README.md#2-incorrect-condition-for-post_only-orders) |
| **Chain / block / date** | Ethereum model · block 0 · 2024-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`placeOrder` is supposed to return 0 when a post_only bid has `price_id <= askTree.best_offer()`. The sign is flipped to `>=`. A passive bid at price 90 against a best ask of 100 is therefore matched, and the bidder pays the aggressive commission: 1% of a 10,000 ether notional, which is 100 ether. The corrected comparison charges 0.

## The vulnerable code

```solidity
uint256 best = askTree.best_offer();
// @> VULN: inverted. Auditors require `if (price_id <= best) return 0`.
bool reject = price_id >= best;
if (post_only && reject) {
    return 0;
}
uint256 fee = notional * AGGRESSIVE_FEE_BPS / 10_000;
```

## Root cause

The reject flag is `price_id >= best`. For every passive bid priced below the best ask that expression is false, so the function falls through into the aggressive fill and charges `AGGRESSIVE_FEE_BPS`. Flipping the sign, as the auditors wrote (`price_id <= best`), returns 0 before any commission is taken.

## Preconditions

- Any trader can call `placeOrder`. No role is required.
- An ask is resting at price id 100.
- The bidder submits `post_only = true` at price id 90 with quantity 10,000.
- Aggressive commission is 100 bps. Passive orders are not meant to pay it.

## Attack walkthrough

1. Read best ask = 100.
2. Evaluate `price_id >= best` for a bid at 90. The flag is false.
3. Skip the early return that should have rejected the post_only order.
4. Price the fill at quantity * 1 ether = 10,000 ether.
5. Charge 1% = 100 ether and pull it from the bidder.
6. Return order id 1, i.e. the bid matched.

## Diagrams

```mermaid
flowchart TD
  A["post_only bid at price 90"] --> B["best ask is 100"]
  B --> C["VULN: price_id >= best is false"]
  C --> D["Bid is matched as aggressive"]
  D --> E["Bidder pays 100 ether commission"]
```

## Impact

The bidder pays 100 ether that a passive post_only order is not supposed to pay. Every post_only bid priced below the touch takes this path. The control, using `price_id <= best`, returns 0 and pulls nothing.

## Remediation

Return 0 when `post_only` and `price_id <= askTree.best_offer()`, before the aggressive fee is computed.

## Fix

**Reject a post_only bid when price_id <= the best ask.** `placeOrder` now sets the reject flag with `price_id <= best`. A post_only bid at 90 against a best ask of 100 returns 0 before the aggressive fee is computed. Storage layout and the external interface are unchanged. This is the comparison MixBytes recommended, and the live OnchainCLOB uses `price_id <= askTrie.best_offer()` for bids.

```diff
         uint256 best = askTree.best_offer(); // S:best
-        // @> VULN: inverted. Auditors require `if (price_id <= best) return 0`.
-        bool reject = price_id >= best; // S:vuln
+        // FIX: reject a post_only bid when price_id <= best, as MixBytes recommended.
+        bool reject = price_id <= best; // S:vuln
         if (post_only && reject) { // S:gate
             return 0;
         }
```

**Why it stops the exploit.** The attack places a post_only bid at price_id 90 while the best ask is 100. On the original code `90 >= 100` is false, so the order is treated as a match and 100 ether of aggressive commission is pulled. With the fix `90 <= 100` is true, `placeOrder` returns 0, `feesTaken` stays 0, the LOB's QUOTE balance stays 0, and the bidder keeps 100 ether. The run completes with 0 profit.

**Provenance.** MixBytes recommended flipping the sign to `if (price_id <= askTree.best_offer()) return 0x0` ([Hanji OnchainCLOB report](https://github.com/mixbytes/audits_public/blob/master/Hanji/OnchainCLOB/README.md#2-incorrect-condition-for-post_only-orders); the same finding is in the [XPress OnchainCLOB PDF](https://github.com/mixbytes/audits_public/blob/master/XPress/OnchainCLOB/XPress%20Protocol%20Security%20Audit%20Report.pdf)). The report marks it Fixed in hanji-contracts commit `70b15ec4`. That repository is private. The verified OnchainCLOB implementation on Etherlink (`0x6c82301bA687F5eaBca7A13824620D1652Eff220`) uses `price_id <= askTrie.best_offer()` for bids. Bid `price_id`s are inverted in `_genPriceId`, so `<=` is the crossing check. The patch applies that comparison to this PoC's `LOB.placeOrder`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres.sol](patch/src/test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres.sol); [test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_patch.sol](test/53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_patch.sol) runs the same `Exploit` against it.

```bash
cd 53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_postOnlyBidPaysAggressiveCommission` (control, original code) | PASS: post_only bid matched, 100 ether aggressive commission pulled |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `orderId` 0, `feeCharged` 0, bidder keeps 100 ether, LOB QUOTE balance 0 |
| `test_patched_aggressiveOrderStillPaysFee` (functionality) | PASS: a non-post_only order still matches and pays the 100 ether fee |
| `test_patched_postOnlyBidPaysNothing` (functionality) | PASS: a post_only bid at 90 returns 0 and charges nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed LOB. "Go to the fix" stops on `price_id <= best`, which now rejects the post_only bid.

## How to reproduce

```bash
cd 53800-incorrect-condition-for-post-only-orders-mixbytes-none-xpres_exp
forge test -vv
```

`run()` is the harm path. The control test uses the corrected comparison or guard and does not produce the loss number.
