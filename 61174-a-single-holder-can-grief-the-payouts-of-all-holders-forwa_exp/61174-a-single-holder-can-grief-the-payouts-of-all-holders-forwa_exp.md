# Remora Pledge: removing a shared forwarder calls `deleteUser`, wiping `calculatedPayout` still owed to every other forwarding holder

> **Vulnerability classes:** griefing · denial-of-service · unsafe-state-deletion
>
> **Reproduction:** A faithful minimal reproduction. The vulnerable `DividendManager._removePayoutForwardAddress` is reproduced VERBATIM (marked `@>`), deployed locally with no fork — a single holder removing a shared forwarder triggers `deleteUser`, permanently wiping $400 of forwarded payouts that other holders are still owed.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forward.md -->
<!-- date: 2025-07 -->

## Root cause

Holders may nominate a shared `forwardAddress`; distributions accumulate each forwarded share onto the forwarder's `calculatedPayout`. Once the forwarder empties its own token balance it loses `isHolder`, so `payoutBalance(forwarder)` reads `0` even though `calculatedPayout` still holds funds owed to the *other* holders who are still forwarding to it.

`_removePayoutForwardAddress` gates the cleanup only on token balance and `payoutBalance`. Both are `0` for a drained non-holder forwarder, so it calls `deleteUser`, which `delete`s the entire `HolderStatus` — including the accumulated `calculatedPayout` that belongs to the still-forwarding holders:

```solidity
function _removePayoutForwardAddress(address holder, address forwardedAddress) internal virtual {
    holder; // silence unused-var warning; faithful to original signature
    if (forwardedAddress != address(0)) {
        if (
            balanceOf(forwardedAddress) == 0 &&
            payoutBalance(forwardedAddress) == 0
        ) deleteUser(forwardedAddress); // @> wipes forwarder.calculatedPayout still owed to other holders
    }
}
```

`payoutBalance` returns `0` for any non-holder, so the second condition is trivially satisfied precisely when the forwarder is holding the largest amount of *unsurfaced* forwarded payouts. The delete condition never inspects `calculatedPayout` itself.

## Why it's exploitable here

- **Attacker-controlled input:** any holder can call `removePayoutForwardAddress` on their own forwarding link at will; the trigger is a permissionless, single-actor call with no timing or funding barrier.
- **No guard:** the delete branch checks `balanceOf == 0 && payoutBalance == 0` but never `calculatedPayout == 0`, so a drained non-holder forwarder is deleted while it still custodies live forwarded payouts.
- **Who funds the loss:** the *other* honest holders still forwarding to that address. In the PoC the attacker sacrifices their own $100 of forwarded payout to destroy the victim's $400 — a 4× griefing ratio.
- **Systemic reach:** every holder pointed at the same forwarder is wiped in a single call, so one griefer can nuke the pooled payouts of an entire forwarding cohort at once.

## Attack path

```mermaid
flowchart TD
    A["Victim and attacker both point at the same shared forwarder"] --> B["5 distributions credit the forwarder's calculatedPayout"]
    B --> C["Forwarder claims, then empties its token balance and loses isHolder"]
    C --> D["5 more distributions accrue $500 into forwarder.calculatedPayout while payoutBalance reads 0"]
    D --> E["Attacker calls removePayoutForwardAddress on itself"]
    E --> F["balance==0 and payoutBalance==0 so deleteUser wipes calculatedPayout"]
    F --> G["Victim permanently loses the $400 still owed"]
```

## Marked-line walkthrough (Playground)

1. **Line 159** — `balanceOf(forwardedAddress) == 0` passes: the forwarder already transferred away its property tokens, so the first delete condition is met.
2. **Line 160 (VULN)** — `payoutBalance(forwardedAddress) == 0` passes because the drained forwarder is no longer a holder, so `payoutBalance` surfaces `0` even though `calculatedPayout` still holds $500. Both conditions now true, `deleteUser(forwarder)` (line 161) runs and zeroes the accumulator — permanently destroying the $400 owed to the still-forwarding victim.

## PoC

```bash
cd 61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa_exp
forge test -vv
```

The exploit test runs the finding's `test_holderForcesForwarderToLosePayouts` sequence — victim (8 tokens) and attacker (1 token) forward to a shared forwarder, 5 distributions credit and are claimed, the forwarder is drained to a non-holder, 5 more distributions accrue `500e6` into its `calculatedPayout`, and the attacker's `removePayoutForwardAddress` call deletes the forwarder — minting the victim's wiped `400e6` (`$400` at 6 decimals) to the loss probe as the harm marker; the fixed-variant control adds `calculatedPayout == 0` to the delete guard, so `deleteUser` is skipped and the victim's loss is `0`, proving the wipe is caused solely by the missing check. Served at `/hacks/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa/`.

## Remediation

In `_removePayoutForwardAddress`, do not call `deleteUser` while the forwarded address still has a non-zero `calculatedPayout` — the payouts accumulated there are owed to the holders still forwarding to it:

```diff
 if (
     balanceOf(forwardedAddress) == 0 &&
     payoutBalance(forwardedAddress) == 0
+    && $._holderStatus[forwardedAddress].calculatedPayout == 0
 ) deleteUser(forwardedHolder);
```

Only delete a forwarder once every claim path is truly drained, so removing a forwarding link can never discard funds owed to third parties.

## Fix

**Keep a forwarder's record while it still holds forwarded payouts.** `_removePayoutForwardAddress()`
now also requires the forwarder's `calculatedPayout` to be `0` before it calls `deleteUser()`. Nothing
else changes: no storage layout change, no interface change, and the extra condition sits on line 160
so the rest of the file keeps its line numbers.

```diff
         if (forwardedAddress != address(0)) {
             if (
                 balanceOf(forwardedAddress) == 0 &&
-                payoutBalance(forwardedAddress) == 0
-            ) deleteUser(forwardedAddress); // @> wipes forwarder.calculatedPayout still owed to other holders
+                payoutBalance(forwardedAddress) == 0 && _holderStatus[forwardedAddress].calculatedPayout == 0 // FIX
+            ) deleteUser(forwardedAddress); // only once nothing is still owed through this forwarder
         }
```

**Why it stops the exploit.** The attack relies on `payoutBalance()` reading `0` for a forwarder that
is no longer a holder, even though its `calculatedPayout` holds the payouts other holders forwarded to
it. The new condition reads `calculatedPayout` directly. In the replayed attack it is `500e6` (400e6 of
the victim's share, 100e6 of the attacker's), so `deleteUser()` is skipped: the attacker's
`removePayoutForwardAddress()` only clears its own forwarding link, nothing is wiped, and the victim's
loss is 0 instead of 400e6. Once the forwarder holds tokens again it can claim the full 500e6.

**Provenance.** This is Cyfrin's Recommended Mitigation in the
[Remora Pledge report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md).
Remora answered "Fixed in commit 7bd2691" and Cyfrin verified it, but the
`remora-projects/remora-smart-contracts` repository is not public (the commit link returns 404), so the
shipped code could not be compared. The recommendation's sample (and the Remediation diff above) passes
`forwardedHolder` to `deleteUser()`, a name that does not exist in that function; the patch keeps
`deleteUser(forwardedAddress)`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa.sol](patch/src/test/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa.sol);
[test/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa_patch.sol](test/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa_patch.sol)
runs the same `Exploit` against it.

```bash
cd 61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_griefWipesForwardedPayouts` (control, original code) | PASS: 500e6 wiped from the forwarder, victim loses 400e6 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: forwarder keeps `calculatedPayout` 500e6, attacker's link cleared, victim loss 0 |
| `test_patched_preservedForwardedPayoutIsClaimable` (payouts recoverable) | PASS: the forwarder regains a token and claims the full 500e6 |
| `test_patched_removeForwarderStillWorks` (removal still works) | PASS: an empty forwarder record is still deleted; the holder is then paid and claims 100e6 directly |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `DividendManager`. "Go to the fix" stops on the delete condition, which
is now false because the forwarder's `calculatedPayout` is 500e6.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forward.md
- Cyfrin report (Remora Pledge, 2025-07-04): https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Vulnerable source (`DividendManager._removePayoutForwardAddress`): https://github.com/remora-projects/remora-smart-contracts/blob/main/contracts/RWAToken/DividendManager.sol#L215-L222
- Related issue #49 (forwarders can lose payouts): https://github.com/remora-projects/remora-smart-contracts/issues/49
- Remora fix commit: https://github.com/remora-projects/remora-smart-contracts/commit/7bd269128ebeac7f2cae0e30d55ee666e8fa21d7
