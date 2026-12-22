# YuzuUSD: A withdrawer who opens a redeem order is paid the fixed pre-yield amount (100e18) at final

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside.md -->

## Root cause

A withdrawer who opens a redeem order is paid the fixed pre-yield amount (100e18) at finalize, while their still-counted shares earned 50e18 of yield during the pending window; that 50e18 leaks to the remaining holder (B's redeemable rises 150e18->200e18), so the withdrawer loses their rightful pro-rata yield.

```solidity
            revert ExceededMaxRedeemOrder(owner, tokens, maxTokens);
        }

        uint256 assets = previewRedeemOrder(tokens); // @> asset value FIXED at current pre-yield price; the redeemed shares are NOT excluded from totalAssets()/totalSupply(), so they keep accruing yield the withdrawer never receives
        address caller = _msgSender();
        uint256 orderId = _createRedeemOrder(caller, receiver, owner, tokens, assets);
```

## Why it's exploitable here

A withdrawer who opens a redeem order is paid the fixed pre-yield amount (100e18) at finalize, while their still-counted shares earned 50e18 of yield during the pending window; that 50e18 leaks to the remaining holder (B's redeemable rises 150e18->200e18), so the withdrawer loses their rightful pro-rata yield.

## Attack path

```mermaid
flowchart TD
  S0["Total assets from balance"]
  S1["Preview deposit shares"]
  S2["Convert shares to assets"]
  S3["Open a redeem order"]
  S4["Lock payout before yield accrues"]
  H["A withdrawer who opens a redeem order is paid the fixed pre-yield amou"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L106** — Total assets from balance: Total assets equal the vault's live asset balance, which grows as yield accrues over time.
2. **L123** — Preview deposit shares: Setup: view converting a deposit amount into the shares it would mint.
3. **L128** — Convert shares to assets: Converts a share amount into assets at the vault's current pool ratio.
4. **L145** — Open a redeem order: Entry point where a holder queues a redeem order to be finalized later, opening a pending window.
5. **L158** — Lock payout before yield accrues: Root cause: freezes the payout at the current pre-yield value; the escrowed shares keep earning yield during the pending window that the withdrawer never receives.
6. **L160** — Store order with frozen amount: Records the order with that frozen `assets` figure, so finalize later pays only the stale pre-yield amount.
7. **L176** — Debit owner's shares to escrow: Debits the redeeming shares from the owner as the order is escrowed, yet they stay counted and keep accruing yield that leaks to remaining holders.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A withdrawer who opens a redeem order is paid the fixed pre-yield amount (100e18) at finalize, while their still-counted shares earned 50e18**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Price a redeem order when it is filled, not when it is created.** `createRedeemOrder()` no
longer locks in the asset amount: the order is stored with `assets = 0`, and `finalizeRedeem()`
pays `previewRedeemOrder(o.tokens)` at the price of the moment it runs, then records that amount
on the order. The escrowed shares still count in `totalSupply()` while the order is pending, so
the yield they earn in that window is paid to the withdrawer. This is the fix YuzuUSD shipped
([commit f51dbc0](https://github.com/Telos-Consilium/ouroboros-contracts/commit/f51dbc082e89e1ad47500d5d8c8fbdb49180b36f)).
The storage layout and the interface are unchanged; `createRedeemOrder()` still returns the
creation-time preview, now only as a quote.

```diff
-        uint256 assets = previewRedeemOrder(tokens); // @> asset value FIXED at current pre-yield price; the redeemed shares are NOT excluded from totalAssets()/totalSupply(), so they keep accruing yield the withdrawer never receives
+        uint256 assets = previewRedeemOrder(tokens); // FIX: only a quote at the current price; the order no longer locks this amount in
         address caller = _msgSender();
-        uint256 orderId = _createRedeemOrder(caller, receiver, owner, tokens, assets);
+        uint256 orderId = _createRedeemOrder(caller, receiver, owner, tokens, 0); // FIX: record no asset amount at creation
 
         emit CreatedRedeemOrder(caller, receiver, owner, orderId, assets, tokens);
@@
         require(!o.finalized, "finalized");
         o.finalized = true;
 
-        uint256 payout = o.assets; // consequence: pays the stale, fixed pre-yield amount, ignoring the yield the escrowed shares accrued while pending
-
+        uint256 payout = previewRedeemOrder(o.tokens); // FIX: price the escrowed shares at fill time, so the yield they earned while pending is paid out
+        o.assets = payout; // FIX: record the amount actually paid
         balanceOf[address(this)] -= o.tokens;
         totalSupply -= o.tokens; // burn escrowed shares only now
         asset.transfer(o.receiver, payout);
```

The rest of the diff (`patch/fix.diff`) only updates comments on the order struct and
`_createRedeemOrder()` to match.

**Why it stops the exploit.** The loss comes from paying A the 100e18 fixed at creation while A's
100 escrowed shares, still half of the 200 in `totalSupply()`, earn 50e18 of the 100e18 yield. With
the fix `finalizeRedeem()` values those shares after the yield: 100 * 300 / 200 = 150e18. A gets its
full pro-rata, B's 100 shares redeem for exactly 150e18 instead of 200e18, and the PoC's own check
`require(withdrawerPayout < withdrawerFair, "no shortfall -> no harm")` reverts, so no lost yield is
recorded.

**Provenance.** Pashov's report marks H-01 resolved and recommends excluding pending orders from
`totalAssets()` and `totalSupply()` at creation. YuzuUSD fixed it differently. In commit
[f51dbc0](https://github.com/Telos-Consilium/ouroboros-contracts/commit/f51dbc082e89e1ad47500d5d8c8fbdb49180b36f),
which is labelled `fix: [L-12]` in the repository and is part of the report's fixes-review
commit [b4f1d18](https://github.com/Telos-Consilium/ouroboros-contracts/tree/b4f1d18d8d21b00394b105e44bdab3739fb3037d),
`createRedeemOrder()` stops computing `assets`, a new order is created with `assets: 0`, and
`fillRedeemOrder()` computes `_previewRedeemOrder(order.tokens, feePpm)` and writes
`order.assets = assets`. The patch applies that change to the PoC's `YuzuOrderBook`, where
`finalizeRedeem()` stands in for the protocol's fill step. The protocol also dropped the
`assets` return value of `createRedeemOrder()`; the patch keeps it as a quote so the interface
does not change. The PoC's negative control `YuzuOrderBookFixed` already models this fix and is
left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside.sol](patch/src/test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside.sol);
[test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_patch.sol](test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pendingWithdrawalLosesYield` (control, original code) | PASS: A is paid 100e18 against a fair 150e18; B's redeemable rises to 200e18; 50e18 lost yield |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no shortfall -> no harm`; no lost yield recorded |
| `test_patched_pendingOrderKeepsItsYield` (same scenario, step by step) | PASS: the order records no amount at creation; A is paid 150e18, B keeps 150e18, the vault holds exactly 150e18 |
| `test_patched_depositsAndRedeemOrdersStillWork` (vault still works) | PASS: a no-yield order returns the 100e18 deposit; after yield, a 40-share order pays 80e18 at price 2.0; oversize orders still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed order book. "Go to the fix" stops on the line in `finalizeRedeem()`
that prices the escrowed shares at fill time.
