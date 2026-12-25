# BAK Staking — the inviter reward counts a flash-loaned invitee stake for the whole time since the last claim

> **Vulnerability classes:** vuln/logic/reward-accounting · vuln/logic/missing-settlement · vuln/defi/flash-loan-amplification
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 137,969,065 and `[PASS] testExploit` plus `[PASS] testControl_NoWaitNoDrain`.

---

## Key info

| | |
|---|---|
| **Loss** | **3,583.688519262273930060 DOT** (~1.8K USD) drained from the staking contract, which held 3,583.99 DOT and was left with 0.30. |
| **Vulnerable contract** | BAK staking [`0x8afEd9008897420CaCeB0aa6d2BdDCEfD9CdCaa3`](https://bscscan.com/address/0x8afed9008897420caceb0aa6d2bddcefd9cdcaa3#code) (unverified, deployed 2023-04) |
| **Victim** | the same staking contract — its DOT, the reward token of pool 6 |
| **Attacker** | EOA [`0x4ec3392516bd59d4fd2f9e66f438ed65af824e2a`](https://bscscan.com/address/0x4ec3392516bd59d4fd2f9e66f438ed65af824e2a); helper/inviter [`0x1a02d6e753e4ac4c10f12a7846b0a4f3364778b6`](https://bscscan.com/address/0x1a02d6e753e4ac4c10f12a7846b0a4f3364778b6); flash-borrower/invitee [`0xd17adfabb2d253d043edeb1ea378b34185afe1f8`](https://bscscan.com/address/0xd17adfabb2d253d043edeb1ea378b34185afe1f8) |
| **Attack tx** | [`0xfc6553ded8889974e1eea73bf6e20e973b9cdc77e31950855f22fecd6c92ec0d`](https://bscscan.com/tx/0xfc6553ded8889974e1eea73bf6e20e973b9cdc77e31950855f22fecd6c92ec0d) |
| **Chain / block / date** | BNB Chain / fork block **137,969,065** (one block before the attack tx 137,969,066) / 2026-12-07 |

## TL;DR

The staking contract pays an inviter, on top of its own staking reward, a referral reward worth 10% of what its invitees have staked. When the inviter claims, that reward is computed as the invitees' stake **as it stands at the moment of the claim** multiplied by the **whole time since the inviter's last claim**. Nothing is settled when an invitee deposits, binds, or withdraws, so a stake that was present for one block can be credited for days.

The attacker pre-positioned an inviter 6.1 days in advance: a helper contract staked 1,000 USDT and had two EOAs bind to it and stake 5 USDT each, giving it the two invitees the referral reward requires. The helper then left its position untouched for 527,715 seconds, so its "time since last claim" grew to 6.1 days while nothing of substance was staked under it.

In the attack transaction a second contract flash-borrowed 4,000,000 USDT from a PancakeSwap V3 pool (400 USDT fee), deposited it into pool 0, called `bindInviter(helper)` **after** the deposit, and had the helper call `claimRewards(0)`. The referral term multiplied the freshly deposited 4,000,000 USDT by the full 6.1 days, paying the helper 24,156.88 BAK as if that money had been staked under it the whole time. The borrowed 4,000,000 USDT was withdrawn and repaid in the same transaction. The helper then used the contract's own fixed-price BAK→pool-token exchange (selector `0x57710894`, 6.74 BAK per DOT) to turn 24,154.06 BAK into **3,583.69 DOT**, draining pool 6's entire DOT balance.

No price is moved and no oracle is read. The wrong value is purely an accounting one: a stake is counted for time during which it was not staked.

Reproduction: the flash-loaned round trip pays 3.15 BNB for the attacker's own 1,410 USDT (the stakes plus the loan fee) and takes **3,583.69 DOT** out of the pool, leaving it with 0.30. The negative control runs the identical preparation and claim **without** the 6.1-day wait: the referral window is zero, `claimRewards` pays nothing, and the pool keeps all of its DOT — so the stale inviter clock is the entire source of the gain.

## The call

The staking contract is unverified; the following reconstructs the inviter-reward term from its calls, storage writes, and fork behaviour.

```solidity
function claimRewards(uint256 pid) external {
    // ... the caller's own staking reward (stake * rate * elapsed) ...

    if (inviteeCount[msg.sender] >= 2) {
        uint256 inviteeStake = totalInviteeStake(msg.sender);          // invitees' stake AS OF NOW
        uint256 elapsed = block.timestamp - lastClaim[msg.sender][pid]; // @> whole gap since last claim
        uint256 referral = inviteeStake * rate[pid] * elapsed / 10;     // 10% referral reward
        _mintReward(msg.sender, referral);
    }
    lastClaim[msg.sender][pid] = block.timestamp;
}
```

`totalInviteeStake(msg.sender)` is read at claim time, but `lastClaim[inviter]` was last written 6.1 days earlier and is never advanced when an invitee deposits, binds, or withdraws. A deposit made one block before the claim is therefore multiplied by the full six-day window. Flash-borrowing the invitee stake makes `inviteeStake` arbitrarily large for the length of a single transaction.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as FlashPool
    participant S as Staking
    participant I as InviterHelper
    participant D as DOTpool
    Note over I,S: 6.1 days earlier stake 1000 USDT and bind two invitees
    A->>F: flash borrow 4000000 USDT
    A->>S: deposit 4000000 USDT into pool 0
    A->>S: bindInviter helper after the deposit
    I->>S: claimRewards 0
    S->>I: pay 24156 BAK for 6.1 days of the new stake
    A->>S: withdraw 4000000 USDT
    I->>S: exchange 24154 BAK for 3583 DOT
    A->>F: repay loan plus 400 USDT fee
```

## Fix

**Settle the inviter's pending referral reward whenever an invitee's bound stake changes, so stake only ever earns for the time it was actually staked.** The bug is that `lastClaim[inviter]` is advanced only on `claimRewards`, while the invitee stake it is multiplied against can change at any time in between. The one-point fix is to add an `_settleInviter` checkpoint at the top of every path that changes an invitee's bound balance (`deposit`, `bindInviter`, `withdraw`): it credits the referral reward on the stake **as it stood up to now**, then moves the inviter's clock to `block.timestamp`, so newly deposited or newly bound stake starts a fresh, zero-length window.

```diff
 function deposit(uint256 amount, uint256 pid) external {
+    address inviter = inviterOf[msg.sender];
+    if (inviter != address(0) && inviteeCount[inviter] >= 2) {
+        _settleInviter(inviter, pid);  // credit reward on the OLD invitee stake, set lastClaim = now
+    }
     _pullAndStake(msg.sender, amount, pid);
     // ...
 }
```

The same `_settleInviter(inviter, pid)` call is added at the start of `bindInviter` (settling the inviter the caller is about to join) and `withdraw`.

**Why it stops the exploit.** The attack deposits 4,000,000 USDT and binds it to the helper, then claims in the same block. With settlement on `deposit` and `bindInviter`, the helper's referral clock is reset to `block.timestamp` the instant the 4,000,000 USDT is attached to it, crediting it only for the stake that was already bound (two 5 USDT invitees) up to that point. When `claimRewards` then runs in the same block, `block.timestamp - lastClaim == 0`, so the referral reward on the borrowed deposit is zero — exactly the outcome of the negative-control test. The borrowed stake can no longer be counted for the 6.1 days it was not present. Honest invitees are unaffected: their stake is settled into the inviter's accrual at the moment it is deposited and continues to earn from there.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222450565615935). The BAK staking contract is unverified on BscScan, so the Solidity above is the recommended fix reconstructed from on-chain behaviour, not a patch the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-BAKStaking_exp -vv
```

`testExploit` replays the attacker's 6.1-day preparation with a single `vm.warp` (the wait is read from the real helper's recorded last-claim time, not typed in), flash-borrows 4,000,000 USDT, and asserts the attacker drains the pool's DOT (measured 3,583.688519262273930060, leaving the contract with under 1% of its DOT). `testControl_NoWaitNoDrain` runs the identical preparation and claim with **no** `vm.warp`: the referral window is zero, `claimRewards` pays 0 BAK, and the staking contract keeps all of its DOT — isolating the stale inviter clock as the sole source of the drain.
