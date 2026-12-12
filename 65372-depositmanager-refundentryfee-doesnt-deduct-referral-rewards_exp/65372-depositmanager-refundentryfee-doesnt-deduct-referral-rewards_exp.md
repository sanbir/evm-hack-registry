# Majority Protocol: An attacker's referrer claims 10 MJT of unbacked referral rewards (5 sock-puppets join+lea

> **Vulnerability classes:** vuln/theft · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards.md -->

## Root cause

An attacker's referrer claims 10 MJT of unbacked referral rewards (5 sock-puppets join+leave a game at net-zero token cost while _refundEntryFee omits the referralRewards decrement), draining tokens honest players contributed to the pool and leaving it insolvent (290e18 < 300e18 owed to winners).

```solidity
        );
        pool.totalCollectedAmount += pool.ticketPrice;
        // @> _payEntryFee CREDITS the referrer on every join (paired with the omission below):
        referralRewards[gameId][Registry(registry).referrers(player)] += pool.ticketPrice * REFERRER_FEE;
        SafeERC20.safeTransferFrom(IERC20(pool.token), player, address(this), pool.ticketPrice);
    }
```

## Why it's exploitable here

An attacker's referrer claims 10 MJT of unbacked referral rewards (5 sock-puppets join+leave a game at net-zero token cost while _refundEntryFee omits the referralRewards decrement), draining tokens honest players contributed to the pool and leaving it insolvent (290e18 < 300e18 owed to winners).

## Attack path

```mermaid
flowchart TD
  S0["Token transferFrom helper"]
  S1["Token symbol field"]
  S2["Game pools mapping"]
  S3["Load pool on join"]
  S4["Referral credited on join"]
  H["An attacker's referrer claims 10 MJT of unbacked referral rewards (5 s"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L45** — Token transferFrom helper: Setup: helper that pulls `value` between accounts and requires the transfer to succeed.
2. **L52** — Token symbol field: Setup: token metadata storage.
3. **L120** — Game pools mapping: Setup: maps each `gameId` to its prize-pool accounting.
4. **L156** — Load pool on join: Loads the game's pool when a player joins and pays the entry fee.
5. **L168** — Referral credited on join: Root cause: credits the referrer on join but `_refundEntryFee` never reverses it, so a join-then-leave leaves an unbacked reward the referrer still claims.
6. **L172** — Refund omits referral decrement: The leave-time refund returns the entry fee but skips the matching `referralRewards` decrement.
7. **L194** — Leave triggers refund: Setup: `leave()` lets a player exit and invokes the flawed refund path.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker's referrer claims 10 MJT of unbacked referral rewards (5 sock-puppets join+leave a game at net-zero token cost while _refundEntr**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Deduct the referrer's reward when an entry fee is refunded.** `_refundEntryFee` now subtracts
the `ticketPrice * REFERRER_FEE` credit that `_payEntryFee` gave the player's referrer on join, so
a join followed by a leave nets the referrer's credit to zero. No other line, state variable or
function signature changes. This is the fix Majority Games shipped
([engage-protocol commit 50a1e6b](https://github.com/Engage-Protocol/engage-protocol/commit/50a1e6bb3a48a6056cbf0678030be0e9424ba052)), verified by Cyfrin.

```diff
         require(!hasRefunded[gameId][player], AlreadyRefunded(player, gameId));
         hasRefunded[gameId][player] = true;
         pool.totalCollectedAmount -= pool.ticketPrice;
-        // @> VULN: _refundEntryFee never decrements referralRewards (missing: referralRewards[gameId][Registry(registry).referrers(player)] -= pool.ticketPrice * REFERRER_FEE;)
+        referralRewards[gameId][Registry(registry).referrers(player)] -= pool.ticketPrice * REFERRER_FEE; // FIX: reverse the join-time credit
         SafeERC20.safeTransfer(IERC20(pool.token), player, pool.ticketPrice);
     }
```

**Why it stops the exploit.** The attack relies on each sock-puppet's join leaving a
`100e18 * 200` referral credit behind after its full refund. With the fix every leave removes the
credit its join added, so after the 5 join+leave cycles the attacker's referrer has a
`referralRewards` entry of 0 and `claimReferral` pays 0 MJT. The exploit's own harm check then
reverts with `attacker did not extract expected amount`, and the pool keeps all 300 MJT the
honest players deposited (vs. 290 MJT and 10 MJT stolen on the original code).

**Provenance.** Cyfrin's Majority Protocol v2.0 audit (finding by Dacian) recommended deducting
the referral reward on refund; Majority Games fixed it in commit 50a1e6b by adding exactly this
line after `pool.totalCollectedAmount -= pool.ticketPrice;`. The patch adds the same line verbatim;
it takes the place of the PoC's `@> VULN` comment line, so no other line number moves.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards.sol](patch/src/test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards.sol);
[test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards_patch.sol](test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_refundOmitsReferralDecrement_drainsPool` (control, original code) | PASS: 10 MJT to the attacker at zero net cost; pool 290 MJT < 300 MJT of honest deposits |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker did not extract expected amount`; referrer credit 0, attacker gets 0, pool keeps 300 MJT |
| `test_patched_referralRewardsStillPaidForStayingPlayers` (functionality) | PASS: a referred player who stays still earns the referrer 2 MJT (2% of 100 MJT); a referred player who leaves is refunded in full and removes only their own credit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `DepositManager`. "Go to the fix" stops on the new line in
`_refundEntryFee` as the first sock-puppet leaves.
