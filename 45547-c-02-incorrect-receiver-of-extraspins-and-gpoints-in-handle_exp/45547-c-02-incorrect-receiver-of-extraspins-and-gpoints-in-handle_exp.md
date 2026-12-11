# Guanciale: Wheel rewards are credited to the VRF coordinator

> **Vulnerability classes:** `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The player receives 0 extra spins and 0 gPoints. The VRF coordinator receives 1 spin and 5 gPoints |
| **Vulnerable contract** | `WheelOfGuantune._handleRewardPayout` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2024-12 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Reward credited to `msg.sender` inside a VRF callback |

## TL;DR

`rawFulfillRandomWords` can only be called by the VRF coordinator. `_handleRewardPayout` still adds extra spins and gPoints to `msg.sender`. The player stored on the spin request stays at zero. One SPIN token is minted to the coordinator.

## Background

Shieldify's December 2024 review of Guanciale Stake, finding C-02, in `WheelOfGuantune`. The team marked the issue fixed. The blamed lines are the `extraSpinsOfUser[msg.sender]` and `gPointsOfUser[msg.sender]` updates.

## The vulnerable code

```solidity
$.extraSpinsOfUser[msg.sender] += extraSpins; // @> VULN: credits the VRF coordinator, not user
// FIX: $.extraSpinsOfUser[user] += extraSpins;
$.gPointsOfUser[msg.sender] += gPoints; // @> VULN: gPoints follow msg.sender as well
// FIX: $.gPointsOfUser[user] += gPoints;
```

## Root cause

The payout function receives the spinning `user` and does not use it. The only address allowed to enter the callback is the coordinator, so `msg.sender` is never the player.

## Preconditions

- A player calls `spin()` and the request stores that player.
- The coordinator later calls `rawFulfillRandomWords`.
- The drawn reward type is extra spins or gPoints.

## Attack walkthrough

1. The player calls `spin`. The request records the player.
2. The coordinator fulfills the request.
3. The extra-spin table returns 1. That 1 is added to the coordinator, and 1 SPIN is minted to the coordinator.
4. The gPoints table returns 5. Those 5 are added to the coordinator.
5. The player's spin balance and gPoints balance are both 0.

## Diagrams

```mermaid
flowchart TD
    A["Player calls spin"] --> B["Request stores the player"]
    B --> C["Coordinator calls rawFulfillRandomWords"]
    C --> D["VULN extra spins added to msg.sender"]
    D --> E["VULN gPoints added to msg.sender"]
    E --> F["Player stays at 0 and coordinator holds 1 SPIN"]
```

## Impact

The player who paid for the spin does not receive the extra spin or the gPoints. The coordinator's extra-spin balance becomes 1 and its SPIN balance becomes 1e18. The same mis-credit applies to gPoints.

## Remediation

Write both balances to the `user` argument, which is the address stored on the spin request, as in the Shieldify diff.

## Fix

**Credit the wheel's rewards to the player stored on the spin request.** `_handleRewardPayout`
writes `extraSpinsOfUser[user]` and `gPointsOfUser[user]` instead of `msg.sender`, and the PoC's
SPIN mint for the extra spin goes to `user` as well. Nothing else changes: storage layout and
interface are as before.

```diff
     function _handleRewardPayout(address user, uint256 rewardId, RewardType rewardType) internal {
-        user; // the spinning player is known here and then ignored
+        // user is the player stored on the spin request (requests[requestId].user)
         if (rewardType == RewardType.ExtraSpins) {
             uint256 extraSpins = $.extraSpinsOfRewardId[$.extraSpinsOfRewardId.length - 1].get(rewardId);
-            $.extraSpinsOfUser[msg.sender] += extraSpins; // @> VULN: credits the VRF coordinator, not user
-            // FIX: $.extraSpinsOfUser[user] += extraSpins;
-            spinToken.mint(msg.sender, extraSpins * 1e18);
+            $.extraSpinsOfUser[user] += extraSpins; // FIX: credit the player, not msg.sender (the VRF coordinator)
+            // the extra spin, and its SPIN token, go to the stored player
+            spinToken.mint(user, extraSpins * 1e18);
         } else if (rewardType == RewardType.GPoints) {
             uint256 gPoints = $.gPointsOfRewardId[$.gPointsOfRewardId.length - 1].get(rewardId);
-            $.gPointsOfUser[msg.sender] += gPoints; // @> VULN: gPoints follow msg.sender as well
-            // FIX: $.gPointsOfUser[user] += gPoints;
+            $.gPointsOfUser[user] += gPoints; // FIX: gPoints go to the player as well
+            // (msg.sender is always the VRF coordinator inside the callback)
             $.totalGPoints = uint128(uint256($.totalGPoints) + gPoints); // STORY5
         }
     }
```

**Why it stops the exploit.** Inside `rawFulfillRandomWords` the caller is always the VRF
coordinator, so any write keyed by `msg.sender` lands on the coordinator. `user` is
`requests[id].user`, the player who spun. With the fix the same run credits the player 1 extra
spin, 5 gPoints and 1 SPIN. The run's check that the player got nothing
(`require(... == 0, "player got spins")`) reverts, the run is rolled back, and the coordinator
holds 0 spins, 0 gPoints and 0 SPIN.

**Provenance.** Shieldify's C-02 recommendation: replace `msg.sender` with `user` in both
balance writes. The report lists the issue as Fixed at its fixes-review commit `f39543b`, but the
Guanciale repository is private, so the shipped code could not be compared. The original contract
only updates the balance; the PoC's model also mints a SPIN token per extra spin, so the patch
sends that mint to `user` too, which is the same intent.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle.sol](patch/src/test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle.sol);
[test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle_patch.sol](test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_coordinator_receives_the_players_reward` (control, original code) | PASS: player 0 spins and 0 gPoints; coordinator 1 spin, 5 gPoints, 1 SPIN |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `player got spins`; coordinator 0 spins, 0 gPoints, 0 SPIN; the same spin and fulfill then give the player 1 spin, 5 gPoints, 1 SPIN |
| `test_patched_eachPlayerGetsOwnReward` (functionality) | PASS: two players, three spins fulfilled out of order: 2 spins / 10 gPoints / 2 SPIN and 1 / 5 / 1, total 15 gPoints; only the coordinator can fulfill |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed wheel. "Go to the fix" stops on the extra-spin write that now credits
the player.

## How to reproduce

```bash
cd 45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle_exp
forge test -vv
```

`test_exploit_coordinator_receives_the_players_reward` asserts the player is at 0 and the coordinator holds 1 spin, 5 gPoints, and 1 SPIN. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Guanciale-Stake-Security-Review.md
- Blamed lines: https://github.com/GuancialeAI/guan-staking-contracts/blob/0762999070df6a738b8d0e22f09e5c776437672c/src/games/WheelOfGuantune.sol#L613-L628
