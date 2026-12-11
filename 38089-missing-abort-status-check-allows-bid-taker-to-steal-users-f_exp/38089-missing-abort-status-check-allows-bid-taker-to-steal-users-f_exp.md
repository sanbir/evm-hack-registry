# Tadle — closing an aborted bid pays the collateral premium

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_exp.sol](test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.md -->
<!-- date: 2024-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the bid taker is credited **0.006** USDC after depositing **0.005**. The extra **0.001** leaves the shared pool |
| **Protocol** | Tadle `DeliveryPlace.closeBidTaker` |
| **Vulnerable code** | `if (offerInfo.offerStatus != OfferStatus.Settled)` |
| **Bug class** | Abort sets `Settled` and the close path never reads `abortOfferStatus` |
| **Finding** | CodeHawks, eeyore — Tadle · id 38089 |
| **Report** | CodeHawks Tadle contest, August 2024, `DeliveryPlace.closeBidTaker` |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.md) |
| **Status** | The report's diff reverts when `abortOfferStatus` is `Aborted`. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The finding's PoC creates an ask for amount **0.01 ether**, **1000** points, collateral rate **12000**, then a taker buys **500** points. `abortAskOffer` refunds the maker **0.007** and sets both `abortOfferStatus` to `Aborted` and `offerStatus` to `Settled`. `closeBidTaker` only rejects offers that are not `Settled`, so it still runs. The collateral fee on the used **0.005** at rate **12000 / 10000** is **0.006**. The taker deposited **0.005**. The extra **0.001** is the premium.

After the maker and the taker withdraw, the pool holds **1.004** above a **1** ether deposit from another user. The fair residual is **1.005**. The difference is the **0.001** premium. Refusing an aborted offer and paying only the **0.005** deposit leaves that premium in the pool. `run()` does not warp.

## The vulnerable code

```solidity
// @> VULN: aborted offers are Settled, and abortOfferStatus is never checked
if (status != PreMarkets.OfferStatus.Settled) {
    revert("InvalidOfferStatus");
}
uint256 usedAmount = pre.AMOUNT() * pre.USED() / pre.POINTS();
uint256 collateralFee = usedAmount * pre.RATE() / pre.SCALER();
userCollateralFee = collateralFee * userRemainingPoints / pre.USED();
```

The quoted lines in the finding are the `OfferStatus.Settled` check and the `userCollateralFee` math that follows it. `abortAskOffer` sets:

```solidity
abortOfferStatus = AbortOfferStatus.Aborted;
offerStatus = OfferStatus.Settled;
```

## Root cause

Abort and a real settlement share the `Settled` status. `closeBidTaker` does not read `abortOfferStatus`, so the penalty branch pays the collateral rate on top of a deposit that was already the taker's own principal.

## Preconditions

- Ask amount **0.01 ether**, **1000** points, collateral rate **12000** (scaler **10000**).
- Taker buys **500** points and deposits **0.005** ether.
- The maker aborts before any points are settled.
- Another user's **1** ether sits in the same pool.

## Attack walkthrough

1. The maker aborts. Maker refund is `0.012 - 0.005` = **0.007**. Status becomes `Settled` and `Aborted`.
2. `closeBidTaker` passes the `Settled` check.
3. `userCollateralFee` is **0.006**.
4. The taker withdraws **0.006**. The pool is **0.001** below the fair residual.

## Diagrams

```mermaid
flowchart TD
  A["Maker aborts the ask"] --> B["Status is Settled and Aborted"]
  B --> C["closeBidTaker checks only Settled"]
  C --> D["Fee is 0.006 on a 0.005 deposit"]
  D --> E["0.001 premium leaves the shared pool"]
```

## Impact

The bid taker receives **0.001** USDC more than they deposited. That premium is the amount the finding describes as taken from another user's collateral in the capital pool. The pool's residual above the other user's **1** ether is **0.004** instead of **0.005**.

## Remediation

Revert in `closeBidTaker` when `offerInfo.abortOfferStatus` is `Aborted`, which is the diff in the finding.

## Fix

**Refuse to close a bid against an aborted offer.** `closeBidTaker()` now reverts with
`Pre offer aborted` when the offer's `abortOfferStatus` is `Aborted`, before the `Settled` check.
The check replaces the comment line, so no other line moves; storage layout and the external
interface are unchanged.

```diff
         uint256 userRemainingPoints = PreMarkets(address(pre)).USED();
         PreMarkets.OfferStatus status = pre.offerStatus();
-        // @> VULN: aborted offers are Settled, and abortOfferStatus is never checked
+        if (pre.abortOfferStatus() == PreMarkets.AbortOfferStatus.Aborted) revert("Pre offer aborted"); // FIX
         if (status != PreMarkets.OfferStatus.Settled) {
             revert("InvalidOfferStatus");
         }
```

**Why it stops the exploit.** The attack needs `closeBidTaker` to treat the aborted ask as a real
settlement and pay the 0.006 collateral fee on a 0.005 deposit. After `abortAskOffer` the offer is
`Aborted`, so the close reverts with `Pre offer aborted` before the fee is computed. The revert
unwinds `run()`: the taker is credited nothing, nothing is withdrawn, and the pool keeps all
1.017 USDC. An offer settled without an abort still closes and pays the fee as before.

**Provenance.** This is the finding's recommendation: revert in `DeliveryPlace::closeBidTaker`
when `offerInfo.abortOfferStatus` is `Aborted` ([AuditVault finding 38089](https://github.com/Auditware/AuditVault/blob/main/findings/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.md)).
No Tadle fix commit or patched redeploy was found; the `Cyfrin/2024-08-tadle` contest repository
has no commits after the contest. In Tadle the taker of an aborted offer recovers the deposit
through `abortBidTaker`, which the synthetic does not model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.sol](patch/src/test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.sol);
[test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_patch.sol](test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_aborted_offer_pays_the_collateral_premium` (control, original code) | PASS: taker credited 0.006 on a 0.005 deposit; pool residual 1.004 instead of 1.005 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Pre offer aborted`; taker gets 0, pool keeps 1.017 |
| `test_patched_settledOfferStillCloses` (functionality) | PASS: a settled, non-aborted offer closes; taker paid the 0.006 fee once, the other user withdraws 1 in full |
| `test_patched_unsettledOfferStillRejected` (functionality) | PASS: an offer that is neither settled nor aborted still reverts with `InvalidOfferStatus` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the abort check in `closeBidTaker`,
where the call now reverts.

## How to reproduce

```bash
cd evm-hack-registry/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_exp
forge test -vv
```

## Sources

- AuditVault finding 38089
- CodeHawks Tadle contest, August 2024
- Cyfrin `2024-08-tadle` `src/core/DeliveryPlace.sol` `closeBidTaker` and `src/core/PreMarkets.sol` `abortAskOffer`, commit `04fd8634`
