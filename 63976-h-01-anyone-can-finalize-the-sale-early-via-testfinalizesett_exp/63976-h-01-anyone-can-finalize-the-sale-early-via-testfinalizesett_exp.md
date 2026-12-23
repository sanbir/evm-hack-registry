# Harmonix Finance: Any unprivileged EOA calls the unprotected public testFinalizeSettlement() to flip settlem

> **Vulnerability classes:** vuln/theft · vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett.md -->

## Root cause

Any unprivileged EOA calls the unprotected public testFinalizeSettlement() to flip settlementFinalized=true, after which every buyer's purchase() reverts permanently (both a fresh buyer and an existing buyer are frozen out); the sale is bricked and allocations locked at an attacker-chosen block. No theft; the blocked payment magnitude (1000e18) is marked to the SINK.

```solidity

    // ── VERBATIM vulnerable function from the finding (contracts/token_sales/
    //    HarTokenSale.sol#L182-L185). External, no owner check, no time check. ──
    function testFinalizeSettlement() external { // @> unprotected public finalize: any EOA flips settlementFinalized and permanently freezes purchase()
        require(!settlementFinalized, "Settlement: finalized");
        _finalizeSettlement();
```

## Why it's exploitable here

Any unprivileged EOA calls the unprotected public testFinalizeSettlement() to flip settlementFinalized=true, after which every buyer's purchase() reverts permanently (both a fresh buyer and an existing buyer are frozen out); the sale is bricked and allocations locked at an attacker-chosen block. No theft; the blocked payment magnitude (1000e18) is marked to the SINK.

## Attack path

```mermaid
flowchart TD
  S0["Reject zero-amount purchase"]
  S1["Unprotected public finalize function"]
  S2["Guard against double finalize"]
  S3["Internal settlement finalizer"]
  S4["Flip settlementFinalized flag"]
  H["Any unprivileged EOA calls the unprotected public testFinalizeSettleme"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L98** — Reject zero-amount purchase: `purchase()` rejects a zero buy amount — a normal buyer-path guard that early finalization will soon make unreachable.
2. **L106** — Unprotected public finalize function: Root-cause bug: `testFinalizeSettlement()` is `external` with no owner or access check, so any EOA can finalize the sale early.
3. **L107** — Guard against double finalize: The lone guard only blocks re-finalizing; it does nothing to stop an unauthorized first caller from triggering it.
4. **L111** — Internal settlement finalizer: Internal routine the unprotected wrapper calls to flip the sale into its finalized state.
5. **L112** — Flip settlementFinalized flag: Sets `settlementFinalized = true`; from here every buyer's `purchase()` reverts and allocations lock permanently.
6. **L123** — Owner state variable: Setup: the privileged `owner` that finalize should have been restricted to but never is.
7. **L128** — Per-buyer accepted allocations: Setup: tracks each buyer's accepted allocation, frozen at whatever block the attacker chose to finalize.

## Fix

**Remove the public testFinalizeSettlement() hook.** The leftover test function
`testFinalizeSettlement()` is deleted from `HarTokenSale`, as Shieldify recommended for H-01
("Remove `testFinalizeSettlement()` in production"; Harmonix's response: Fixed). The internal
`_finalizeSettlement()`, `purchase()`, the storage layout and the rest of the interface are
unchanged. The deleted lines are replaced by comments, so the line numbers stay the same. The
banner comment above `contract HarTokenSale` now says the hook is removed instead of calling the
contract vulnerable.

```diff
-    // ── VERBATIM vulnerable function from the finding (contracts/token_sales/
-    //    HarTokenSale.sol#L182-L185). External, no owner check, no time check. ──
-    function testFinalizeSettlement() external { // @> unprotected public finalize: any EOA flips settlementFinalized and permanently freezes purchase()
-        require(!settlementFinalized, "Settlement: finalized");
-        _finalizeSettlement();
-    }
+    // ── FIX: the leftover test hook testFinalizeSettlement() (contracts/token_sales/
+    //    HarTokenSale.sol#L182-L185) is removed, as the audit recommended. ──
+    // FIX: no external function lets an arbitrary caller flip settlementFinalized,
+    //    so nobody can close the sale early and purchase() stays open to buyers.
+    //    The real HarTokenSale settles only via finalizeSettlement() (onlyOwner,
+    //    after saleConfig.settleTime), which keeps using _finalizeSettlement().
```

The patched copy of the PoC's `Exploit` still sends the same `testFinalizeSettlement()` calldata.
It goes through a one-function interface declared at the end of the file, because the patched
sale no longer has that function:

```diff
-        sale.testFinalizeSettlement();
+        IHarTokenSaleV1(address(sale)).testFinalizeSettlement();
```

**Why it stops the exploit.** The attack is a single call: an account with no role calls
`testFinalizeSettlement()` and flips `settlementFinalized`, after which every `purchase()` reverts.
With the fix, the sale has no function for that selector and no fallback, so the call reverts
with empty data and `run()` reverts with it. `settlementFinalized` stays `false`, both buyers can
keep purchasing, and no FROZEN-SALE harm marker reaches the sink (0 instead of 1000e18).

**Provenance.** Shieldify's recommendation for H-01, which the team marked Fixed (fixes review
commit `67d060f`). The `harmonixfi/core-contracts` repository is not public, so the shipped diff
could not be inspected; the same report's H-02 quotes the post-fix `HarTokenSale` (commit
`979b550`), where settlement goes through `finalizeSettlement()` with `onlyOwner` and a
`settleTime` check. The patch only removes the hook. An owner check on the hook (what the PoC's
own `HarTokenSaleFixed` control contract does) would not block this PoC's model: the `Exploit`
deploys the sale itself and would be its owner.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett.sol](patch/src/test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett.sol);
[test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett_patch.sol](test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_anyoneFinalizesSettlement_freezesPurchases` (control, original code) | PASS: alice buys 1000e18, the exploit flips `settlementFinalized`, bob's and alice's next purchases revert, 1000e18 marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; flag not set, no buyer blocked, 0 marked at the sink |
| `test_patched_outsiderCannotFreezeSale` | PASS: an outside account's call to the old selector fails with empty data; the flag stays `false`; bob and alice buy again (3000e18 accepted and held by the sale) |
| `test_patched_purchaseStillWorks` | PASS: two purchases add up to 1000e18 and the payment is pulled; a zero amount reverts with `Sale: zero amount` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed sale. Because the fix deletes a function, no fixed line runs; "Go
to the fix" stops on the `contract HarTokenSale {` line, the contract's function dispatcher, where
the finalize call finds no function and reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Any unprivileged EOA calls the unprotected public testFinalizeSettlement() to flip settlementFinalized=true, after which every buyer's purch**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
