# Superform: A user who cancels a pending redeem has their per-controller accumulatorShares/accumulator

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab.md -->

## Root cause

A user who cancels a pending redeem has their per-controller accumulatorShares/accumulatorCostBasis wiped by `delete superVaultState[controller]`, so every subsequent fulfillRedeem reverts INSUFFICIENT_SHARES() and their 100 shares' full asset backing (100e18) is frozen in the strategy forever.

```solidity
        uint256 pendingShares = state.pendingRedeemRequest;
        if (pendingShares == 0) revert REQUEST_NOT_FOUND();
        delete superVaultState[controller]; // @> BUG: wipes accumulatorShares/accumulatorCostBasis, not just the pending request
        emit RedeemRequestCanceled(controller, pendingShares);
    }

```

## Why it's exploitable here

A user who cancels a pending redeem has their per-controller accumulatorShares/accumulatorCostBasis wiped by `delete superVaultState[controller]`, so every subsequent fulfillRedeem reverts INSUFFICIENT_SHARES() and their 100 shares' full asset backing (100e18) is frozen in the strategy forever.

## Attack path

```mermaid
flowchart TD
  S0["Per-controller state struct field"]
  S1["Accumulate shares on deposit"]
  S2["Request a redeem"]
  S3["Record pending redeem amount"]
  S4["Cancel guards zero controller"]
  H["A user who cancels a pending redeem has their per-controller accumulat"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L90** — Per-controller state struct field: Setup: `averageWithdrawPrice` is one field of the per-controller state that cancel will wipe.
2. **L111** — Accumulate shares on deposit: Deposit grows `accumulatorShares`, the cost-basis that backs the controller's future redeem.
3. **L118** — Request a redeem: `requestRedeem` marks how many shares the controller intends to redeem.
4. **L129** — Record pending redeem amount: Stores the request into `pendingRedeemRequest` for later fulfillment.
5. **L137** — Cancel guards zero controller: Cancel-redeem rejects a zero `controller` address before proceeding.
6. **L142** — Cancel wipes all controller state: Root cause: cancel runs `delete superVaultState[controller]`, wiping accumulatorShares/costBasis — all backing, not just the pending request.
7. **L147** — Fulfill now reverts forever: `fulfillRedeem` reverts `INSUFFICIENT_SHARES` after cancel, freezing the user's 100 shares' 100e18 backing.

## Fix

**Clear only the pending-request fields on cancel instead of deleting the controller's state.**
`cancelRedeem` no longer runs `delete superVaultState[controller]`. It sets `pendingRedeemRequest`
and `averageRequestPPS` to 0 and leaves `accumulatorShares`, `accumulatorCostBasis`, `maxWithdraw`
and `averageWithdrawPrice` as they were. The struct, the storage layout and the interface are
unchanged. This is the fix Superform shipped
([v2-periphery commit 3eaca330](https://github.com/superform-xyz/v2-periphery/commit/3eaca3306572873f38fd25dfab5ab5c9e4580076),
"fix(#45): safe cancel").

```diff
         SuperVaultState storage state = superVaultState[controller];
         uint256 pendingShares = state.pendingRedeemRequest;
         if (pendingShares == 0) revert REQUEST_NOT_FOUND();
-        delete superVaultState[controller]; // @> BUG: wipes accumulatorShares/accumulatorCostBasis, not just the pending request
+        // Only clear pending request metadata
+        state.pendingRedeemRequest = 0;
+        state.averageRequestPPS = 0;
         emit RedeemRequestCanceled(controller, pendingShares);
     }
```

**Why it stops the exploit.** The freeze comes from the cancel zeroing the accumulators that the
deposit wrote, so the fulfill check `requestedShares > state.accumulatorShares` fails for any later
request. With the fix, the cancel keeps the deposit's 100e18 `accumulatorShares` and 100e18
`accumulatorCostBasis`. After the re-request, the fulfill check compares 100e18 with 100e18 and passes.
The strategy pays the user the full 100e18 cost basis and keeps 0. The PoC's
`require(fulfillReverted, "harm not reproduced: fulfill did not revert")` then reverts, so the run is
rolled back and no LOCKED-SHARES are minted to the sink.

**Provenance.** Spearbit (MiloTruck) recommended a separate struct for the pending request, so that
`_handleCancelRedeem` could restore `accumulatorShares`, `accumulatorCostBasis` and
`averageWithdrawPrice` to their values from before the request. Superform shipped a smaller change:
the cancel clears only the two pending-request fields and does not touch the accumulators or the
claimable fields. The patch applies that change verbatim, including its comment line, so the code
after the cancel moves down 2 lines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab.sol](patch/src/test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab.sol);
[test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab_patch.sol](test/63081-cancelled-redeem-requests-make-shares-permanently-unredeemab_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63081-cancelled-redeem-requests-make-shares-permanently-unredeemab_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancelledRedeemPermanentlyLocksShares` (control, original code) | PASS: fulfill reverts, accumulators 0, 100e18 assets stay frozen in the strategy, 100e18 LOCKED-SHARES at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "harm not reproduced: fulfill did not revert", 0 LOCKED-SHARES. The same sequence step by step: cancel keeps 100e18 shares / 100e18 cost basis, and the fulfill pays the user 100e18 with 0 left in the strategy |
| `test_patched_cancelKeepsAccountingForLaterRedeems` (functionality) | PASS: an aggregated 60e18 request is cancelled, and a second cancel reverts `REQUEST_NOT_FOUND`. Redeems of 40e18 then 60e18 pay out exactly the 100e18 deposited and draw the accumulators to 0. A further 1e18 redeem still reverts `INSUFFICIENT_SHARES` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the cancel, which now resets only
`pendingRedeemRequest` and `averageRequestPPS`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63081-cancelled-redeem-requests-make-shares-permanently-unredeemab_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A user who cancels a pending redeem has their per-controller accumulatorShares/accumulatorCostBasis wiped by `delete superVaultState[control**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
