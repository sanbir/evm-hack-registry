# GaugeController drops infinite VotingEscrow locks

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d.md -->
<!-- date: 2025-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 100-token finite lock takes all 10000 emission tokens. The 9900 infinite lock is weighted 0 |
| **Vulnerable contract** | `GaugeController.vote` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · one block · 2025-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Vote bias is recomputed as slope times time, and an infinite lock has slope 0 |

## TL;DR

An infinite lock stores slope 0 and a constant bias equal to the deposit. `vote_for_gauge_weights` ignores that bias and sets `new_bias = slope * userWeight / 10000 * (lock_end - block.timestamp)`. The product is 0, so the vote does not move the gauge.

Alice locks 9900 forever and votes 100 percent for gauge A. Bob locks 100 for 100 seconds, which makes his slope times that duration equal 100, and votes 100 percent for gauge B. Gauge A bias stays 0. Gauge B bias is 100. A 10000 emission pot split by those biases pays Bob 10000 and Alice 0. Counting the locked amount when the slope is 0 pays Alice 9900 and Bob 100.

The 10-day vote cooldown is not part of this bug and is not in the reduction, so both votes land in one block. `run` does not warp.

## The vulnerable code

```solidity
uint256 newSlope = slope * userWeight / 10_000;
uint256 newDt = lockEnd - block.timestamp;
// @> VULN: infinite lock slope is 0, so this bias is 0
uint256 newBias = newSlope * newDt;
biasOf[gauge] = biasOf[gauge] + newBias - oldBias;
```

## Root cause

The controller rebuilds bias from the slope. An infinite lock has no slope, so the rebuild throws away the deposit.

## Preconditions

- Alice's escrow point has slope 0, amount 9900, and an end after the current timestamp.
- Bob's finite lock has slope `amount / duration`, so `slope * dt` equals 100.
- Emissions are split by the stored gauge biases. The pot is 10000.

## Attack walkthrough

1. Alice locks 9900 with slope 0. Bob locks 100 for 100 seconds.
2. Alice votes for gauge A. The new bias is 0.
3. Bob votes for gauge B. The new bias is 100.
4. The 10000 pot is split by the biases. Alice is allocated 0. Bob is allocated 10000, and the exploit holds the pot.
5. Control: infinite bias is the locked amount. Alice is paid 9900. Bob is paid 100.

## Diagrams

```mermaid
flowchart TD
    Lock[Alice locks 9900 forever with slope 0] --> Vote[Her vote writes bias 0]
    Vote --> Bob[Bob locks 100 and writes bias 100]
    Bob --> Pot[Bob takes the 10000 emission]
    Pot --> Fix[Counting the infinite deposit pays Alice 9900]
```

## Impact

Bob's gauge receives 10000 emission tokens that should have been split 9900 to Alice and 100 to Bob. Alice's voting power is zero for the epoch.

## Remediation

When the escrow slope is 0, set the vote bias from the locked amount times the weight, not from `slope * dt`.

## Fix

**Count an infinite lock's deposit as vote bias.** `vote` now treats `lockEnd == type(uint256).max` as an infinite lock and sets `newBias` to `lockedAmount * userWeight / 10000`. The vote stores that bias so a later vote can subtract it. Finite locks still use `slope * dt`. The constructor, `countInfinite` flag, and external `vote` interface stay the same. This is the formula Yield Basis shipped in `GaugeController.vote_for_gauge_weights` ([f46a125](https://github.com/yield-basis/yb-core/commit/f46a125604c6f16d3522ddd4a40969dbfd3ff8e6), weight scaling in [a97447e0](https://github.com/yield-basis/yb-core/commit/a97447e0d075cd584c2370ee8ac0c5bf1b8c8c19)).

```diff
     struct VotedSlope {
         uint256 slope;
+        uint256 bias; // FIX: stored so a later vote can subtract an infinite lock's constant bias
         uint256 power;
         uint256 end;
     }
...
         VotedSlope memory old = voteUserSlopes[msg.sender][gauge];
-        uint256 oldDt = old.end > block.timestamp ? old.end - block.timestamp : 0;
-        uint256 oldBias = old.slope * oldDt;
+        uint256 oldBias;
+        if (old.end == type(uint256).max) {
+            oldBias = old.bias;
+        } else {
+            uint256 oldDt = old.end > block.timestamp ? old.end - block.timestamp : 0;
+            oldBias = old.slope * oldDt;
+        }
         uint256 newSlope = slope * userWeight / 10_000;
-        uint256 newDt = lockEnd - block.timestamp;
         uint256 newBias;
-        if (countInfinite && slope == 0) {
+        // FIX: infinite lock end is max and slope is 0; bias is the locked amount
+        if (lockEnd == type(uint256).max) {
             newBias = escrow.lockedAmount(msg.sender) * userWeight / 10_000;
         } else {
-            // @> VULN: infinite lock slope is 0, so this bias is 0
+            uint256 newDt = lockEnd - block.timestamp;
             newBias = newSlope * newDt;
         }
         biasOf[gauge] = biasOf[gauge] + newBias - oldBias;
-        voteUserSlopes[msg.sender][gauge] = VotedSlope(newSlope, userWeight, lockEnd);
+        voteUserSlopes[msg.sender][gauge] = VotedSlope(newSlope, newBias, userWeight, lockEnd);
```

**Why it stops the exploit.** Alice still locks 9900 forever and votes 100 percent for gauge A. The patched `vote` writes bias 9900 instead of 0. Bob's finite lock still writes bias 100. `run` then hits `require(biasA == 0, "infinite vote ignored")` and reverts, so the 10000 pot is not paid out. On the original code the same run paid Bob 10000 and Alice 0.

**Provenance.** MixBytes recommended updating the `new_bias` calculation to support infinite locks and listed the finding as fixed in `4378752a`. That commit did not change `GaugeController`. The protocol first counted infinite locks in [f46a125](https://github.com/yield-basis/yb-core/commit/f46a125604c6f16d3522ddd4a40969dbfd3ff8e6): when `lock_end` is max, bias comes from the VotingEscrow point and is stored on `VotedSlope`. [a97447e0](https://github.com/yield-basis/yb-core/commit/a97447e0d075cd584c2370ee8ac0c5bf1b8c8c19) then scaled that bias by `user_weight / 10000`. This PoC's escrow has no `get_last_user_point`; for an infinite lock that point's bias equals the deposit, so the patch reads `lockedAmount`. The PoC's existing `countInfinite` branch already used that product, but `Exploit` constructs the controller with `countInfinite = false`, so the patch applies the protocol check on every vote.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d.sol](patch/src/test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d.sol); [test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d_patch.sol](test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: gauge A bias 0, Bob takes 10000, Alice gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `infinite vote ignored`; pot not kept |
| `test_patched_infiniteAndFiniteVotesStillSplit` (honest votes) | PASS: biases 9900 and 100, split 9900 / 100 |
| `test_patched_infiniteRevoteReplacesBias` (re-vote) | PASS: half weight writes 4950, zero weight clears the gauge |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed controller. "Go to the fix" stops on the infinite-lock branch that writes Alice's 9900 bias.

## How to reproduce

```bash
cd evm-hack-registry/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d_exp
forge test -vv
```

## Sources

- [AuditVault finding 61924](https://github.com/Auditware/AuditVault/blob/main/findings/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d.md)
- [MixBytes Yield Basis DAO audit](https://github.com/mixbytes/audits_public/blob/master/Yield%20Basis/DAO/README.md)
- [GaugeController.vy at 3352c612](https://github.com/yield-basis/yb-core/blob/3352c612fc33e48f1a106da41f63810f31bc38be/contracts/dao/GaugeController.vy)
