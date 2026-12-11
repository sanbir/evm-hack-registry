# Accountable: A partially-filled redeem controller re-requests; the never-decremented request.totalValue

> **Vulnerability classes:** vuln/theft · vuln/locked-funds · vuln/unfair-mint · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none.md -->

## Root cause

A partially-filled redeem controller re-requests; the never-decremented request.totalValue inflates the averaged request.sharePrice, crediting ~500 assets for 200 shares worth 400 at true price 2, letting the controller drain the ~100 surplus base-assets from the pooled vault to the attacker EOA.

```solidity
        if (remainingShares == 0) {
            _delete(controller, requestId);
        } else {
            _queue.requests[requestId].shares = remainingShares; // @> totalValue is NOT decremented here — it stays inflated after a partial fill
        } // @audit the totalValue is not updated here.
    }
```

## Why it's exploitable here

A partially-filled redeem controller re-requests; the never-decremented request.totalValue inflates the averaged request.sharePrice, crediting ~500 assets for 200 shares worth 400 at true price 2, letting the controller drain the ~100 surplus base-assets from the pooled vault to the attacker EOA.

## Attack path

```mermaid
flowchart TD
  S0["Token name field"]
  S1["Share balances mapping"]
  S2["Submit redeem request"]
  S3["Branch on request-price mode"]
  S4["Reduce request by filled shares"]
  H["A partially-filled redeem controller re-requests; the never-decremente"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L40** — Token name field: Setup: declares the vault token's public `name`.
2. **L44** — Share balances mapping: Setup: standard `balanceOf` mapping for vault shares.
3. **L124** — Submit redeem request: `requestRedeem` records a controller's shares and price; re-calling it on a partial fill re-averages the stored price.
4. **L145** — Branch on request-price mode: Selects the `RequestPrice` path where the request's own `sharePrice` governs the payout.
5. **L171** — Reduce request by filled shares: `_reduce` computes `remainingShares` left after a partial fulfillment of the redeem request.
6. **L184** — Shares decremented, value kept: Root cause: writes back `remainingShares` but never decrements `request.totalValue`, so a re-request inflates the averaged `sharePrice`.
7. **L197** — Transfer surplus assets out: Pays `asset` to the recipient — the step that drains the ~100 surplus base-assets to the attacker.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A partially-filled redeem controller re-requests; the never-decremented request.totalValue inflates the averaged request.sharePrice, crediti**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Subtract the filled value from request.totalValue on a partial fill.** On a partial fill,
`_reduce()` now lowers `request.totalValue` by the assets the fill just credited
(`shares * request.sharePrice / precision`) before it writes the remaining shares. That is the
only change: the storage layout, the interface, the averaging in `requestRedeem` and the
full-fill path (`_delete`) are as before.

```diff
         if (remainingShares == 0) {
             _delete(controller, requestId);
         } else {
-            _queue.requests[requestId].shares = remainingShares; // @> totalValue is NOT decremented here — it stays inflated after a partial fill
-        } // @audit the totalValue is not updated here.
+            _queue.requests[requestId].totalValue -= shares.mulDiv(_queue.requests[requestId].sharePrice, _precision); // FIX: drop the filled value too
+            _queue.requests[requestId].shares = remainingShares;
+        }
     }
```

**Why it stops the exploit.** The theft needs a stale `totalValue` at the re-request. With the
fix, the 50-share partial fill leaves the request at `{shares: 50, totalValue: 100, sharePrice: 2}`
instead of `{50, 200, 2}`. Re-requesting 100 shares at price 2 then averages 300 / 150 = 2, not
400 / 150 = 2.666..., and the full fill of 150 shares credits 300. The controller is credited
400 for 200 shares, exactly the fair amount, so there is no surplus: the run's
`require(buggyCredited > fairCredited)` reverts with `no over-credit`, nothing leaves the pool and
even 1 wei above the 400 cannot be withdrawn. The subtraction cannot underflow: `sharePrice` is
the floor of `totalValue / shares`, so the value of any fill of at most `shares` is at most
`totalValue`.

**Provenance.** Cyfrin's recommendation was to remove the `processingMode` logic altogether, or to
decrease the redeemed assets from `request.totalValue` in `_reduce()`. Accountable fixed the
finding in commit `4e5eef5` of its private `credit-vaults-internal` repository (not publicly
reachable); Cyfrin's verification note says `processingMode` and `totalValue` were removed. That
redesign prices requests at the vault price, which this reproduction does not model, and its code
is not published, so the patch applies the recommendation's second option. It is the same change
as the PoC's own `AccountableAsyncRedeemVaultFixed` negative control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none.sol](patch/src/test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none.sol);
[test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none_patch.sol](test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_partialRedemptionInflatesSharePrice_stealsAssets` (control, original code) | PASS: credited 499999999999999999900 for 200 shares worth 400e18; 99999999999999999900 drained to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no over-credit`; replaying the sequence credits exactly 400e18, a 400e18 + 1 withdrawal reverts, the attacker holds 0 and the pool keeps 1,000,000e18 |
| `test_patched_partialFillsAndReRequestsPayFairValue` (functionality) | PASS: 100 @ 2, fill 50, re-request 50 @ 4 averages to 3; two further partial fills pay 400e18 in total, the request is deleted and `withdraw` pays 400e18; `VaultPrice` mode partial fills still work |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops in the partial fill's `_reduce()`, on
the line that now lowers `totalValue`.
