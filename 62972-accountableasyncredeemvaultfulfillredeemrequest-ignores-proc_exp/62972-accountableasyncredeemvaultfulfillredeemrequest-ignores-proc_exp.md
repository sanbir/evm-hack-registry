# Accountable: A RequestPrice redeemer who locked a 100-asset guarantee at request-time price (1e18) is s

> **Vulnerability classes:** vuln/locked-funds · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc.md -->

## Root cause

A RequestPrice redeemer who locked a 100-asset guarantee at request-time price (1e18) is settled at the lower fulfilment-time price (0.5e18) and paid only 50 assets, losing 50 that stay retained in the vault for the remaining holders.

```solidity

// ─────────────────────────────────────────────────────────────────────────────
// VULNERABLE vault. fulfillRedeemRequest body is VERBATIM from the finding:
// it passes sharePrice() (the CURRENT price) instead of the stored request price.
// ─────────────────────────────────────────────────────────────────────────────
contract AccountableAsyncRedeemVault is AccountableAsyncRedeemVaultBase {
```

## Why it's exploitable here

A RequestPrice redeemer who locked a 100-asset guarantee at request-time price (1e18) is settled at the lower fulfilment-time price (0.5e18) and paid only 50 assets, losing 50 that stay retained in the vault for the remaining holders.

## Attack path

```mermaid
flowchart TD
  S0["Return current share price"]
  S1["Assign new request ID"]
  S2["Record pending shares"]
  S3["Reduce fulfilled request"]
  S4["Abstract fulfill declaration"]
  H["A RequestPrice redeemer who locked a 100-asset guarantee at request-ti"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L119** — Return current share price: Returns the vault's live `_currentSharePrice` — the fulfilment-time price wrongly used to settle request-price redeems.
2. **L132** — Assign new request ID: Increments `_nextRequestId` to tag a fresh redeem request.
3. **L144** — Record pending shares: Adds the caller's shares to `pendingShares` when a redeem request is opened.
4. **L155** — Reduce fulfilled request: `_reduce` decrements a controller's request as its shares get fulfilled.
5. **L167** — Abstract fulfill declaration: Declares the virtual `fulfillRedeemRequest` that concrete strategies must implement.
6. **L171** — Read request-time locked price: Returns the request's stored `sharePrice` — the 1e18 guarantee that fulfilment ignores when the market price drops.
7. **L195** — Fulfill ignores locked price: Root cause: this `fulfillRedeemRequest` settles at fulfilment-time price instead of the request's locked price, underpaying the redeemer 50 assets.

## Fix

**Settle RequestPrice redeems at the price stored with the request.** `fulfillRedeemRequest` now
checks `processingMode`: under `CurrentPrice` it still passes the live `sharePrice()`, under
`RequestPrice` it passes `_queue.requests[requestId].sharePrice`, the price `requestRedeem` stored.
Nothing else changes: the queue, `_fulfillRedeemRequest`, `claim`, the storage layout and the
external interface are the same.

```diff
 contract AccountableAsyncRedeemVault is AccountableAsyncRedeemVaultBase {
     constructor(address _asset, address _operator) AccountableAsyncRedeemVaultBase(_asset, _operator) {}
 
     function fulfillRedeemRequest(address controller, uint256 shares) public override onlyOperatorOrStrategy {
-        _fulfillRedeemRequest(_requestIds[controller], controller, shares, sharePrice()); // @> ignores processingMode==RequestPrice: uses CURRENT sharePrice() not stored request.sharePrice
+        uint256 price;
+        if (processingMode == ProcessingMode.CurrentPrice) {
+            price = sharePrice();
+        } else {
+            uint128 requestId = _requestIds[controller];
+            price = _queue.requests[requestId].sharePrice; // FIX: RequestPrice settles at the price locked at request time
+        }
+        _fulfillRedeemRequest(_requestIds[controller], controller, shares, price);
         _reduce(controller, shares);
     }
 }
```

(The comment above the contract changes from "VULNERABLE vault" to "PATCHED vault"; see
`patch/fix.diff`.)

**Why it stops the exploit.** The run locks a 100-share redeem at a share price of 1e18 (a
100-asset guarantee), drops the price to 0.5e18, and has the operator fulfil. On the original
code fulfilment uses the current 0.5e18 and the redeemer can claim only 50 assets, while the
other 50 stay in the vault. With the fix the vault is in `RequestPrice` mode, so fulfilment reads
the stored 1e18: `assets = 100e18 * 1e18 / 1e18 = 100e18`. `claim()` pays the full 100 assets,
the run's own check `require(receivedAssets == 50e18, "expected 50 assets under buggy fulfilment")`
reverts, and nothing is marked to the sink (0 LOCKED-ASSET instead of 50).

**Provenance.** Cyfrin's Recommended Mitigation in the
[Accountable v2.0 report](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports/2025-10-16-cyfrin-accountable-v2.0.pdf):
branch on `processingMode` and read the stored request price under `RequestPrice`. The
recommendation's sample code is missing the opening brace after the `if`; the patch implements
its intent with balanced braces. Accountable did not apply this change: it answered that the
finding no longer applies because `processingMode` was removed in commit `4e5eef5` of
`Accountable-Protocol/credit-vaults-internal`, a private repository, so that shipped code cannot
be inspected or reproduced here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc.sol](patch/src/test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc.sol);
[test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc_patch.sol](test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fulfillUsesCurrentPrice_shortsRequestPriceRedeemer` (control, original code) | PASS: the redeemer receives 50 of the guaranteed 100 assets; 50 stay in the vault and 50 LOCKED-ASSET are marked to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "expected 50 assets under buggy fulfilment"; the same steps against the patched vault pay the redeemer 100 assets and leave 0 in the vault |
| `test_patched_currentPriceModeUsesLivePrice` | PASS: a `CurrentPrice` vault still settles at the live 0.5e18 (50 assets) |
| `test_patched_requestPriceHonouredOnPartialFulfilments` | PASS: two partial fulfilments, one after the price rises to 1.5e18 and one after it falls to 0.5e18, both settle at the locked 1e18 (100 assets total); a non-operator cannot fulfil |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the line that reads the locked
1e18 from the stored request instead of the current 0.5e18.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A RequestPrice redeemer who locked a 100-asset guarantee at request-time price (1e18) is settled at the lower fulfilment-time price (0.5e18)**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
