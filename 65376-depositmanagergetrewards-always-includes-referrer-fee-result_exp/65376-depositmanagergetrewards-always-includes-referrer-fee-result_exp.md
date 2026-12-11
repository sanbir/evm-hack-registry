# Majority Protocol: In a game with no referrers

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65376-depositmanagergetrewards-always-includes-referrer-fee-result.md -->

## Root cause

In a game with no referrers, getRewards still subtracts REFERRER_FEE (2%), so 2% of the pool (20e18 of 1000e18) is withheld from the winner and locked in DepositManager as an unclaimable referral accrued to address(0).

```solidity
     */
    function getRewards(uint256 gameId) public view returns (uint256) {
        return gamePools[gameId].totalCollectedAmount
            * (BASIS_POINTS - (gamePools[gameId].creatorFee + gamePools[gameId].protocolFee + REFERRER_FEE)) / BASIS_POINTS; // @> REFERRER_FEE is subtracted unconditionally, even when the game had no referrers, so 2% of the pool is never paid to the winner and is stranded
    }

```

## Why it's exploitable here

In a game with no referrers, getRewards still subtracts REFERRER_FEE (2%), so 2% of the pool (20e18 of 1000e18) is withheld from the winner and locked in DepositManager as an unclaimable referral accrued to address(0).

## Attack path

```mermaid
flowchart TD
  S0["Referrer fee constant 2%"]
  S1["Reward always subtracts referrer fee"]
  S2["Set payout gameId field"]
  S3["Record protocol fee"]
  S4["Load pool for payout"]
  H["In a game with no referrers, getRewards still subtracts REFERRER_FEE ("]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L96** — Referrer fee constant 2%: Setup: `REFERRER_FEE` is 200 basis points (2%).
2. **L107** — Reward always subtracts referrer fee: Root cause: the winner's reward always deducts `REFERRER_FEE` even with no referrers, stranding 2% of the pool as a referral owed to `address(0)`.
3. **L114** — Set payout gameId field: Setup: fills the `gameId` field of the payout record.
4. **L117** — Record protocol fee: Setup: stores the protocol fee in the payout struct.
5. **L143** — Load pool for payout: Loads the game's pool to compute and pay the winner.
6. **L155** — Transfer reward to winner: Sends the (2%-short) reward to the `winner`, leaving the withheld fee stuck in the contract.
7. **L168** — Creator fee struct field: Setup: declares the `creatorFee` field of the pool struct.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65376-depositmanagergetrewards-always-includes-referrer-fee-result_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **In a game with no referrers, getRewards still subtracts REFERRER_FEE (2%), so 2% of the pool (20e18 of 1000e18) is withheld from the winner **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Deduct only the referral rewards actually accrued from the winners' pool.** `payEntryFee` now
accrues a referral reward only when the player has a referrer and adds it to a new per-game
`totalReferralRewards`; `getRewards` deducts that total instead of a flat `REFERRER_FEE`. The new
mapping is appended after the existing state variables, so the storage layout is unchanged, and
no function or signature changes.

```diff
     uint256 public constant BASIS_POINTS = 10000;
-
+    mapping(uint256 gameId => uint256 totalReferralRewards) public totalReferralRewards; // FIX: referral rewards owed to real referrers (new slot, appended)
 ...
     function getRewards(uint256 gameId) public view returns (uint256) {
         return gamePools[gameId].totalCollectedAmount
-            * (BASIS_POINTS - (gamePools[gameId].creatorFee + gamePools[gameId].protocolFee + REFERRER_FEE)) / BASIS_POINTS; // @> REFERRER_FEE is subtracted unconditionally, even when the game had no referrers, so 2% of the pool is never paid to the winner and is stranded
+            * (BASIS_POINTS - (gamePools[gameId].creatorFee + gamePools[gameId].protocolFee)) / BASIS_POINTS - totalReferralRewards[gameId] / BASIS_POINTS; // FIX: deduct the referral rewards actually accrued, not a flat REFERRER_FEE
     }
 ...
         pool.totalCollectedAmount += pool.ticketPrice;
-        referralRewards[gameId][referrer] += pool.ticketPrice * REFERRER_FEE;
+        if (referrer != address(0)) { // FIX: a player without a referrer owes no referral reward
+            referralRewards[gameId][referrer] += pool.ticketPrice * REFERRER_FEE;
+            totalReferralRewards[gameId] += pool.ticketPrice * REFERRER_FEE; // FIX: track the total owed to referrers
+        }
         MiniToken(pool.token).transferFrom(msg.sender, address(this), pool.ticketPrice);
```

**Why it stops the exploit.** The 2% is stranded because `getRewards` holds back `REFERRER_FEE`
for referrers who do not exist, while the matching referral is credited to `address(0)`, which
can never claim it. With the fix no ticket in this game accrues a referral, `totalReferralRewards`
is 0, and the winner is paid 900e18 of the 1000e18 pool instead of 880e18. After the creator and
protocol take 50e18 each, the manager holds 0 instead of 20e18. The PoC's run requires the 20e18
to be stranded, so it reverts with `residual must equal REFERRER_FEE slice` and no LOCKED-GAME is
marked to the sink. Referred tickets still reserve their 2% for the referrer.

**Provenance.** This implements Cyfrin's recommendation: track the total referral rewards in a
new storage variable and deduct that total in `getRewards`
([report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-27-cyfrin-majority-protocol-v2.0.md)).
Taken literally the recommendation changes nothing when there are no referrers, because
`_payEntryFee` credits the 2% to `referrers(player)`, which is `address(0)`, and the total would
include it; the patch therefore skips the accrual when there is no referrer. The `getRewards`
expression is the one Majority later shipped in
[d40b04e](https://github.com/Engage-Protocol/engage-protocol/commit/d40b04ee0189b8b8919cfca68c44083888c1b9de).
Majority's response to this finding was different:
[e090f2e](https://github.com/Engage-Protocol/engage-protocol/commit/e090f2e1b5f42eb212fdbda7be94ccf295281075)
adds a `CLAIMER_ROLE` that can withdraw the referral rewards credited to `address(0)`, so the 2%
goes to the protocol instead of staying locked, and the winner is still paid 88%. That needs
`AccessControl`, which this model does not have, and it does not pay the winner, so it is not
used here. (The comment at the top of the PoC file says e090f2e added `totalReferralRewards`; it
did not, that came in d40b04e.)

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65376-depositmanagergetrewards-always-includes-referrer-fee-result.sol](patch/src/test/65376-depositmanagergetrewards-always-includes-referrer-fee-result.sol);
[test/65376-depositmanagergetrewards-always-includes-referrer-fee-result_patch.sol](test/65376-depositmanagergetrewards-always-includes-referrer-fee-result_patch.sol)
runs the same `Exploit` against it and replays its payout steps.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_getRewardsStrandsReferrerFeeWhenNoReferrers` (control, original code) | PASS: winner paid 880e18, 20e18 stranded in the manager, equal to the `address(0)` referral |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `residual must equal REFERRER_FEE slice`; replayed payout gives the winner 900e18 and leaves the manager with 0 |
| `test_patched_referrersStillPaid` (functionality) | PASS: 4 of 10 tickets referred, the referrer claims 8e18, the winner gets 892e18, the manager ends with 0 |
| `test_patched_allReferredUnchanged` (functionality) | PASS: all tickets referred, the winner gets 880e18 as before and the referrer claims 20e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `getRewards` returning 900e18
instead of 880e18.
