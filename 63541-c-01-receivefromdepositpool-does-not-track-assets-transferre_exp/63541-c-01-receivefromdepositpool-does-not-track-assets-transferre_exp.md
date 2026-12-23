# Elytra: receiveFromDepositPool reads balanceBefore and balanceAfter with no transfer between them 

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre.md -->

## Root cause

receiveFromDepositPool reads balanceBefore and balanceAfter with no transfer between them so received is always 0; claimableAssets never increases, every withdrawer's claim pays 0 while 10e18 WHYPE stays permanently locked in the unstaking vault.

```solidity
        uint256 balanceBefore = IERC20(asset).balanceOf(address(this));
        // Assets should be transferred before calling this function
        uint256 balanceAfter = IERC20(asset).balanceOf(address(this));
        uint256 received = balanceAfter - balanceBefore; // @> balanceBefore and balanceAfter are read with NO transfer between them, so received is ALWAYS 0
        claimableAssets[asset] += received;
        emit AssetsReceivedFromDepositPool(asset, received);
```

## Why it's exploitable here

receiveFromDepositPool reads balanceBefore and balanceAfter with no transfer between them so received is always 0; claimableAssets never increases, every withdrawer's claim pays 0 while 10e18 WHYPE stays permanently locked in the unstaking vault.

## Attack path

```mermaid
flowchart TD
  S0["Read balance after, no transfer"]
  S1["received always computes to zero"]
  S2["Withdrawer calls claim()"]
  S3["Read vault asset balance"]
  S4["Pay is min(owed, balance)"]
  H["receiveFromDepositPool reads balanceBefore and balanceAfter with no tr"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L87** — Read balance after, no transfer: Reads `balanceAfter` right after `balanceBefore`, but no token transfer happens between the two snapshots.
2. **L88** — received always computes to zero: Root cause: `received = balanceAfter - balanceBefore` with no transfer in between is always 0, so `claimableAssets` never grows.
3. **L95** — Withdrawer calls claim(): The `claim` function is the path a withdrawer uses to pull their owed assets out to `to`.
4. **L97** — Read vault asset balance: Reads the vault's current `asset` balance to cap the payout at whatever is actually on hand.
5. **L98** — Pay is min(owed, balance): `pay` is the lesser of `owed` and balance; since `owed` was never credited it resolves to 0, so the claim pays nothing.
6. **L111** — claimableAssets never increases: `claimableAssets` maps asset to owed amount — the accounting the broken `received` calc leaves permanently at zero.
7. **L116** — Restrict caller to deposit pool: Setup: guards `receiveFromDepositPool` so only the deposit pool can invoke it.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63541-c-01-receivefromdepositpool-does-not-track-assets-transferre_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **receiveFromDepositPool reads balanceBefore and balanceAfter with no transfer between them so received is always 0; claimableAssets never inc**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Credit the amount the deposit pool reports instead of a same-call balance diff.**
`receiveFromDepositPool` now takes an `amount` argument from the deposit pool and adds it to
`claimableAssets[asset]`, and the deposit pool passes the amount it transferred. The rest of the
vault is unchanged: same storage layout, same `onlyDepositPool` guard, same
`AssetsReceivedFromDepositPool` event and the same `claim` path.

```diff
-    function receiveFromDepositPool(address asset) external onlyDepositPool {
+    function receiveFromDepositPool(address asset, uint256 amount) external onlyDepositPool {
         // All assets are now ERC20 tokens (including WHYPE)
-        uint256 balanceBefore = IERC20(asset).balanceOf(address(this));
-        // Assets should be transferred before calling this function
-        uint256 balanceAfter = IERC20(asset).balanceOf(address(this));
-        uint256 received = balanceAfter - balanceBefore; // @> balanceBefore and balanceAfter are read with NO transfer between them, so received is ALWAYS 0
+        // FIX: the deposit pool transfers the assets BEFORE this call, so a balance read
+        // before and after inside this call always differs by 0. The deposit pool now
+        // passes the amount it transferred, and the vault credits exactly that amount.
+        uint256 received = amount;
         claimableAssets[asset] += received;
         emit AssetsReceivedFromDepositPool(asset, received);
     }
```

The other side of the fix is the caller. In this PoC the `Exploit` contract plays the deposit
pool, so its call now passes the amount it just transferred, as the deposit pool's
`transferAssetToUnstakingVault` would after the fix:

```diff
-        vault.receiveFromDepositPool(address(asset));
+        vault.receiveFromDepositPool(address(asset), AMOUNT);
```

**Why it stops the exploit.** The vulnerable vault measured the transfer with two balance reads
inside the same call, after the pool had already moved the tokens, so it credited 0 while
10e18 WHYPE sat in the vault and every claim paid 0. With the fix the credit no longer depends
on a balance diff: a pool that passes the transferred amount gets the full 10e18 credited and
the withdrawer claims all of it. In the PoC's run the pool moves 10e18 WHYPE in and reports it,
so `claimableAssets` becomes 10e18 and the PoC's own `require(buggyClaimable == 0, ...)` fails:
`run()` reverts with "claimable must stay 0 under the bug", nothing is stranded and the sink holds
0 LOCKED-WHYPE (10e18 in the vulnerable run).

**Provenance.** This is the [Pashov Audit Group report's](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md)
recommendation for C-01: take an explicit `amount` from the deposit pool and add it to
`claimableAssets`. The report marks the finding Resolved and lists a fixes-review commit
(`0722d6f`) in `ElytraProtocol/contracts`, but that repository is not public, so the shipped
code could not be checked. The recommendation's sample drops the event; the patch keeps it and
emits the credited amount. The only change outside the vault is the deposit pool's call, which
the new signature requires.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre.sol](patch/src/test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre.sol);
[test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre_patch.sol](test/63541-c-01-receivefromdepositpool-does-not-track-assets-transferre_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_receivedAlwaysZero_assetsLockedForever` (control, original code) | PASS: `claimableAssets` stays 0, the claim pays 0, 10e18 WHYPE locked in the vault, 10e18 LOCKED-WHYPE at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with "claimable must stay 0 under the bug" because 10e18 was credited; afterwards the vault holds 0 WHYPE and the sink 0 LOCKED-WHYPE |
| `test_patched_depositPoolCreditsAndUserClaimsFull` | PASS: the pool transfers 10e18 and reports it; 10e18 is credited and the withdrawer claims all of it, nothing stranded |
| `test_patched_batchesAccumulateAndOnlyDepositPoolCredits` | PASS: 3e18 + 7e18 batches accumulate to 10e18 and are paid out; an outside caller is rejected with `not deposit pool` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops in the vault on `uint256 received = amount;`,
which credits the 10 WHYPE the pool transferred.
