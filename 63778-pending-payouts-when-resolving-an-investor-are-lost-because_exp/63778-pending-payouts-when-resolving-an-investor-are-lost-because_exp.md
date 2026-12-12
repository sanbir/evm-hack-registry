# Remora: resolveUser migrates a departing investor's pending dividend into DividendManager._resolve

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63778-pending-payouts-when-resolving-an-investor-are-lost-because.md -->

## Root cause

resolveUser migrates a departing investor's pending dividend into DividendManager._resolvedPay[newAddress], which no function ever reads, so P=1,000 USDC (1000000000 units) stays permanently locked in the manager and the new address can never claim it; a second resolve to the same address also overwrites and destroys the prior amount.

```solidity

    // ── VERBATIM vulnerable function from the finding ──────────────────────────
    function _resolvePay(address oldAddress, address newAddress) internal {
        _getHolderManagementStorage()._resolvedPay[newAddress] = SafeCast.toUint128(_claimPayout(oldAddress)); // @> migrates payout into _resolvedPay[newAddress], but NO function ever reads it -> funds locked; also overwrites any prior value
        emit PaymentResolved(oldAddress, newAddress);
    }
```

## Why it's exploitable here

resolveUser migrates a departing investor's pending dividend into DividendManager._resolvedPay[newAddress], which no function ever reads, so P=1,000 USDC (1000000000 units) stays permanently locked in the manager and the new address can never claim it; a second resolve to the same address also overwrites and destroys the prior amount.

## Attack path

```mermaid
flowchart TD
  S0["Token symbol storage"]
  S1["Holder-management storage accessor"]
  S2["Clear the holder's pending dividend"]
  S3["Migrate payout to new address"]
  S4["Write into a mapping nothing reads"]
  H["resolveUser migrates a departing investor's pending dividend into Divi"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L48** — Token symbol storage: Setup: token metadata field, part of the same security-token contract state layout.
2. **L107** — Holder-management storage accessor: Setup: returns the storage struct holding each investor's `pending` dividends and the `_resolvedPay` mapping written on resolve.
3. **L116** — Clear the holder's pending dividend: `_claimPayout` zeroes the old holder's `pending` balance and returns it — this returned amount is what resolve then misfiles.
4. **L121** — Migrate payout to new address: `_resolvePay` moves a departing investor's pending dividend from `oldAddress` to their `newAddress` during a resolve.
5. **L122** — Write into a mapping nothing reads: Root cause: the migrated payout is stored in `_resolvedPay[newAddress]`, which no claim function ever reads, so the 1,000 USDC is permanently locked.
6. **L149** — Read-only view of resolved pay: `resolvedPayOf` merely views `_resolvedPay`; there is no matching function to withdraw it, confirming the funds have no exit.
7. **L161** — Emit payment-resolved event: Setup: emits `PaymentResolved` on the migration; the event fires even though the moved dividend is now unclaimable.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63778-pending-payouts-when-resolving-an-investor-are-lost-because_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **resolveUser migrates a departing investor's pending dividend into DividendManager._resolvedPay[newAddress], which no function ever reads, so**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Let the new address claim the payout migrated to it on resolve.** `claimPayout()` now adds the
caller's `_resolvedPay` entry to its own settled payout and clears that entry before the transfer.
`_resolvePay` adds to `_resolvedPay[newAddress]` instead of overwriting it, so a second resolve to
the same address keeps the earlier amount. The storage layout, the external interface and
`_claimPayout` are unchanged.

```diff
     function _resolvePay(address oldAddress, address newAddress) internal {
-        _getHolderManagementStorage()._resolvedPay[newAddress] = SafeCast.toUint128(_claimPayout(oldAddress)); // @> migrates payout into _resolvedPay[newAddress], but NO function ever reads it -> funds locked; also overwrites any prior value
+        _getHolderManagementStorage()._resolvedPay[newAddress] += SafeCast.toUint128(_claimPayout(oldAddress)); // FIX: accumulate (a second resolve to newAddress no longer overwrites); claimPayout pays it out
         emit PaymentResolved(oldAddress, newAddress);
     }
     // ───────────────────────────────────────────────────────────────────────────
 
     /// @notice ChildToken::resolveUser -> DividendManager::_resolvePay entry point.
     function resolveUser(address oldAddress, address newAddress) external {
         _resolvePay(oldAddress, newAddress);
     }
 
-    /// @notice The ONLY payout claim path. It pays the caller's own settled
-    ///         payout and NEVER consults _resolvedPay -> migrated amounts are
-    ///         unreachable.
+    /// @notice Pays the caller's own settled payout plus any payout resolveUser migrated to it.
     function claimPayout() external {
-        uint256 amount = _claimPayout(msg.sender);
+        HolderManagementStorage storage $ = _getHolderManagementStorage();
+        uint256 amount = _claimPayout(msg.sender) + $._resolvedPay[msg.sender]; // FIX: the migrated payout is claimable by newAddress
+        $._resolvedPay[msg.sender] = 0; // FIX: cleared before the transfer, so it is paid once
         dividendToken.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** In the run, `resolveUser` settles the old account's 1,000 USDC
(1000000000 units) and records it in `_resolvedPay[newAddress]`. On the vulnerable code the new
address's `claimPayout()` reads only its own pending payout (0), so it receives nothing and the
1,000 USDC stays in the manager. With the fix the same call computes 0 + 1000000000, clears the
record and transfers the 1,000 USDC to the new address; the manager's balance drops to 0. The
run's check that the new address received nothing (`require(newReceived == 0, ...)`) then reverts
with `new address could not claim the migrated payout`, the whole run is rolled back and no
LOCKED-USDC is marked to the sink.

**Provenance.** Remora fixed this finding in commit
[1a69894](https://github.com/remora-projects/remora-dynamic-tokens/commit/1a698942c15a8a0ab7b866bca2a6409bcb221828),
and Cyfrin verified that payouts of resolved users are claimable by the `newAddress` via
`ChildToken::claimPayout`. The repository is no longer public (the commit URL returns 404) and
Cyfrin's published PDF for this audit is a summary without the findings' code, so the patch
implements the described fix in the PoC's `claimPayout`: it pays and clears
`_resolvedPay[msg.sender]` together with the caller's own payout. The finding also notes that a
second resolve to the same `newAddress` overwrites the earlier amount; changing that write from `=`
to `+=` is our addition and is not confirmed as part of the shipped commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63778-pending-payouts-when-resolving-an-investor-are-lost-because.sol](patch/src/test/63778-pending-payouts-when-resolving-an-investor-are-lost-because.sol);
[test/63778-pending-payouts-when-resolving-an-investor-are-lost-because_patch.sol](test/63778-pending-payouts-when-resolving-an-investor-are-lost-because_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_resolvedPay_isPermanentlyLocked` (control, original code) | PASS: 1000000000 recorded in `_resolvedPay[new]`, the new address claims 0, 1000000000 stays locked in the manager and is marked at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `new address could not claim the migrated payout`; step by step, the new address receives 1000000000, the manager holds 0 and `_resolvedPay[new]` is cleared |
| `test_patched_secondResolveAccumulates` (functionality) | PASS: two resolves of 400 and 600 USDC to the same address add up to 1,000 USDC, paid once; a second claim pays nothing |
| `test_patched_ownAndResolvedPayoutClaimable` (functionality) | PASS: a holder never involved in a resolve still gets its own 250 USDC; a holder with 300 USDC of its own plus a migrated 1,000 USDC gets 1,300 USDC once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the `claimPayout` line that adds the
migrated payout to the caller's own.
