# LEND: `claimLend` never resets accrued rewards, draining LEND reserves

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `claimLend` reward-grant loop and `grantLendInternal` are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/148 -->

## Root cause

In [`Lend-V2/src/LayerZero/CoreRouter.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L402)'s `claimLend()`, the final loop grants each holder their accrued LEND via `grantLendInternal()` but ignores its return value and never resets `lendStorage.lendAccrued`. Because the accrued balance survives the payout, a user can call `claimLend()` again and again and re-collect the same reward every time. The vulnerable lines, reproduced verbatim:

```solidity
for (uint256 j = 0; j < holders.length;) {
    uint256 accrued = lendStorage.lendAccrued(holders[j]);
    if (accrued > 0) {
@>      grantLendInternal(holders[j], accrued);
    }
    unchecked {
        ++j;
    }
}
```

`grantLendInternal()` transfers the LEND and returns the un-granted remainder (0 on success), but the caller discards it. Compound's correct implementation writes that remainder back — `lendAccrued[holders[j]] = grantLendInternal(holders[j], lendAccrued[holders[j]]);` — zeroing the balance so a reward is paid exactly once. Here the balance is left untouched.

## Why it's exploitable here

Following the synthetic reproduction:

1. The attacker legitimately accrues `100e18` LEND exactly once. The router holds `1000e18` of LEND reserves funded for all other users.
2. The attacker calls `claimLend([attacker], …)`. `grantLendInternal` transfers `100e18` but leaves `lendStorage.lendAccrued[attacker] == 100e18`.
3. The attacker calls `claimLend` again — the same `100e18` is paid out. Five repeats pay `500e18` more.
4. After 6 calls the attacker holds `600e18` for a single `100e18` entitlement — `500e18` drained straight out of other users' reserves.

## Attack path

```mermaid
flowchart TD
  S0["Deploy the LEND reward token"]
  S1["Iterate the claim's markets"]
  S2["Distribute supplier accrual"]
  S3["Accrued reward is never reset"]
  S4["Read the router's LEND reserve"]
  H["Same reward re-paid 6x — 500e18 drained"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L42** — Deploy the LEND reward token: Setup: the LEND reward token is deployed and minted into the router as the shared reserve that backs every user's accrued rewards.
2. **L115** — Iterate the claim's markets: claimLend walks the caller-supplied markets, running the accrual bookkeeping before it reaches the final reward-granting loop.
3. **L127** — Distribute supplier accrual: For each holder, claimLend triggers supplier LEND distribution to bring the accrued reward up to date before it is paid out.
4. **L133** — Accrued reward is never reset: Root cause: the grant loop pays out lendStorage.lendAccrued via grantLendInternal but never resets it, so the same reward is re-claimable every call.
5. **L156** — Read the router's LEND reserve: grantLendInternal reads the router's LEND balance, the shared reserve, to confirm it can still cover the unchanged accrued amount.
6. **L158** — Pay the same reward again: While the reserve still covers the accrued amount the router transfers it once more, so each repeated claim re-pays the same reward until reserves drain.

## Fix

**Write grantLendInternal's remainder back to lendAccrued after each claim.** The grant loop in
`claimLend` keeps the value `grantLendInternal` returns (0 once the LEND is transferred, the full
amount if the router cannot cover it) and stores it with a new `LendStorage.updateLendAccrued`
setter. Nothing else in `claimLend` or `grantLendInternal` changes; the storage layout and the
router's interface are unchanged, and `LendStorage` only gains the setter. The patched copy also
replaces the box-drawing characters in its comment rules with ASCII hyphens (comments only), so
the Playground's source lines line up with the executed code.

```diff
     function setAccrued(address user, uint256 amount) external {
         lendAccrued[user] = amount;
     }
 
+    function updateLendAccrued(address user, uint256 amount) external {
+        lendAccrued[user] = amount;
+    }
+
     function distributeBorrowerLend(address, address) external {}
```

```diff
         for (uint256 j = 0; j < holders.length;) {
             uint256 accrued = lendStorage.lendAccrued(holders[j]);
             if (accrued > 0) {
-                grantLendInternal(holders[j], accrued); // @> VULN: return value ignored & lendAccrued never reset -> same reward re-claimable every call
+                uint256 remaining = grantLendInternal(holders[j], accrued); // FIX: keep what could not be granted
+                lendStorage.updateLendAccrued(holders[j], remaining); // FIX: write it back, so a paid reward is reset to 0
             }
             unchecked {
                 ++j;
```

**Why it stops the exploit.** The drain depends on `lendAccrued` still reading 100e18 after it has
been paid. With the fix the first `claimLend` transfers the 100e18, `grantLendInternal` returns 0
and that 0 is written to `lendAccrued`, so claims 2 to 6 find nothing owed and pay nothing. The
attacker receives 100e18 instead of 600e18, the run's own check
(`require(totalReceived == ACCRUED * CLAIMS)`) reverts with `did not re-claim the same reward`, and
the whole run rolls back: the router keeps its 1000e18 LEND. Replaying the six claims outside that
check pays exactly 100e18 and leaves 900e18 in the router. Writing back the remainder rather than
a flat 0 keeps a reward the router cannot cover yet owed instead of erasing it.

**Provenance.** The mitigation in
[Sherlock issue #148](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/148):
store `grantLendInternal`'s return value through a new `LendStorage.updateLendAccrued`, the reset
Compound's Lendtroller does with `lendAccrued[holders[j]] = grantLendInternal(...)`. The sponsor
confirmed the issue and Sherlock links a fix commit (`tenfinance/Lend-V2@8df0853`), but that
repository is not public, so its exact change could not be checked; the patch implements the
recommendation. In the PoC's `LendStorage` double the new setter is unrestricted, like the
double's existing `setAccrued` seeding hook; in Lend-V2 it would sit behind `LendStorage`'s
`onlyAuthorized` modifier so only the router can call it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves.sol](patch/src/test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves.sol);
[test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves_patch.sol](test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_repeatedClaims_drainLendReserves` (control, original code) | PASS: 100e18 accrued, 600e18 received over 6 claims, 500e18 profit |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `did not re-claim the same reward`; router keeps 1000e18, attacker holds 0; 6 claims outside the check pay 100e18 once, 900e18 left |
| `test_patched_claimPaysAccruedOnceAndKeepsUnpaid` (functionality) | PASS: two holders paid 100e18 and 250e18 once, new accrual paid on the next claim, an accrual larger than the reserve stays owed and is paid in full after a refill |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the line that writes the 0
remainder back to `lendAccrued` after the first payout.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **accrue 100e18 once, call `claimLend` 6x to receive 600e18, draining 500e18 of other users' LEND reserves**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
