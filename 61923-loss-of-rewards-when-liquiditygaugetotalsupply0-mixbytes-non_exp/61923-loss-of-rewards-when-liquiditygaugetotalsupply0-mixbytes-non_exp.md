# LiquidityGauge drops a reward interval when totalSupply is 0

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non.md -->
<!-- date: 2025-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 reward tokens stay in the gauge. The later staker claims 0 |
| **Vulnerable contract** | `LiquidityGauge._checkpoint` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · one block · 2025-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `unsafe_div` by a zero supply returns 0 and the interval is still consumed |

## TL;DR

`_checkpoint` adds `unsafe_div(1e36 * dt, totalSupply)` to the inverse-supply integral and then sets the integral time to `block.timestamp`. Vyper `unsafe_div` returns 0 when `totalSupply` is 0. The vested `d_reward` is multiplied by that zero growth, so it is marked processed and credited to nobody.

Here the reward window is one second, built by storing `integral.t = block.timestamp - 1` in the same transaction. No `warp` runs inside `run`. A 1000 token reward is funded, the gauge is checkpointed with no stakers, and a staker who deposits afterwards claims 0. The 1000 remains on the gauge. If one share is deposited before the same checkpoint, that staker is paid the 1000.

## The vulnerable code

```solidity
uint256 elapsed = block.timestamp - integralInv.t;
uint256 supply = totalSupply;
// @> VULN: unsafe_div by totalSupply 0 returns 0 and this interval is discarded
uint256 invDelta = _unsafeDiv(1e36 * elapsed, supply);
integralInv.v += invDelta;
integralInv.t = block.timestamp;
```

## Root cause

A zero supply is treated as a completed interval instead of an interval that should stay open until someone is staked.

## Preconditions

- Reward tokens are vested across a timestamp that is later than the last integral time. The one-second gap is stored up front.
- `totalSupply` is 0 at that checkpoint.

## Attack walkthrough

1. Mint and approve 1000 reward tokens. `fund` sets the window to the previous second and pulls the tokens.
2. `poke` vests 1000 and checkpoints. The integral does not grow. Time advances.
3. A staker deposits 1 share in the same block and claims. The claim pays 0.
4. The gauge still holds 1000.
5. Control: the share is deposited first. The same fund and claim pay 1000 and leave 0 stuck.

## Diagrams

```mermaid
flowchart TD
    Fund[Fund 1000 rewards while nobody is staked] --> Div[unsafe_div by totalSupply 0 returns 0]
    Div --> Burn[The 1000 is processed and credited to nobody]
    Burn --> Late[A later staker in the same block claims 0]
    Late --> Fix[A share deposited first is paid the 1000]
```

## Impact

1000 reward tokens are frozen in the gauge. The staker who arrives after the empty checkpoint cannot claim them. The control pays that staker the full 1000.

## Remediation

Do not advance the integral time, and do not vest, while `totalSupply` is 0. The next depositor then still receives the interval.

## Fix

**Skip the empty-supply checkpoint and leave the reward interval open.** `_checkpoint` now
requires `totalSupply > 0` before `unsafe_div` and before writing `integralInv.t` or
`rateIntegral.t`. `_vest` also returns without increasing `processed` while nobody is staked.
Storage layout, the constructor flag, and the external functions are unchanged.

```diff
     function _vest() internal returns (uint256 d) {
-        if (rewardFinish > rewardLast && processed < rewardTotal) {
+        if (totalSupply > 0 && rewardFinish > rewardLast && processed < rewardTotal) {
             d = (rewardTotal - processed) * (block.timestamp - rewardLast) / (rewardFinish - rewardLast);
             if (processed + d > rewardTotal) d = rewardTotal - processed;
             processed += d;
         }
     }
...
             uint256 supply = totalSupply;
-            if (!keepEmptyTime && supply == 0) {
+            if (supply == 0) {
                 // fixed: do not consume the empty interval
             } else {
                 // @> VULN: unsafe_div by totalSupply 0 returns 0 and this interval is discarded
                 uint256 invDelta = _unsafeDiv(1e36 * elapsed, supply);
...
             uint256 dt = block.timestamp - rateIntegral.t;
             uint256 grown = integralInv.v - invAtToken;
-            if (dt > 0 && (keepEmptyTime || totalSupply > 0)) {
+            if (dt > 0 && totalSupply > 0) {
                 rateIntegral.v += (grown * dReward) / dt;
                 rateIntegral.t = block.timestamp;
                 invAtToken = integralInv.v;
```

**Why it stops the exploit.** `poke` still runs while `totalSupply` is 0, but vesting returns 0
and the checkpoint takes the skip branch, so the one-second interval stays open and the 1000 is
not marked processed. The later deposit and `claim` then vest and credit with supply `1 ether`.
The staker is paid 1000 and the gauge holds 0. `run()` still asserts `claimedAmt == 0`, so it
reverts with `nothing credited` and the whole call rolls back.

**Provenance.** MixBytes recommends checking `totalSupply() > 0` before `unsafe_div`
([finding 2](https://github.com/mixbytes/audits_public/blob/master/Yield%20Basis/DAO/README.md#2-loss-of-rewards-when-liquiditygaugetotalsupply0)).
The report marks the finding Fixed in
[yb-core 4378752](https://github.com/yield-basis/yb-core/commit/4378752a0bb17169648a8711598a18372a93de7f),
but that commit does not change `LiquidityGauge._checkpoint`, and later `master` still advances
the integral when supply is 0. Checking only the division is not enough: advancing `t` or
vesting while supply is 0 still discards the interval. The patch applies the recommendation and
keeps `t` and `processed` unchanged until someone is staked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non.sol](patch/src/test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non.sol);
[test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non_patch.sol](test/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: claimed 0, 1000e18 stuck on the gauge |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `nothing credited`; replay of fund/poke/deposit/claim pays the staker 1000e18 and leaves 0 stuck |
| `test_patched_stakerStillReceivesRewards` (functionality) | PASS: a share deposited before funding still claims 1000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gauge. "Go to the fix" stops on the `supply == 0` skip that leaves
the interval open.

## How to reproduce

```bash
cd evm-hack-registry/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non_exp
forge test -vv
```

## Sources

- [AuditVault finding 61923](https://github.com/Auditware/AuditVault/blob/main/findings/61923-loss-of-rewards-when-liquiditygaugetotalsupply0-mixbytes-non.md)
- [MixBytes Yield Basis DAO audit](https://github.com/mixbytes/audits_public/blob/master/Yield%20Basis/DAO/README.md)
- [LiquidityGauge.vy at 3352c612](https://github.com/yield-basis/yb-core/blob/3352c612fc33e48f1a106da41f63810f31bc38be/contracts/dao/LiquidityGauge.vy)
