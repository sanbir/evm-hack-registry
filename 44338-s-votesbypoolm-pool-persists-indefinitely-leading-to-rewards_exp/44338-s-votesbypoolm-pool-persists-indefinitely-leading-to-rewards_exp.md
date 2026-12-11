# EYWA — expired locks keep directing gauge rewards

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards.md -->
<!-- date: 2024-11 -->

## Key info

| | |
|---|---|
| **Protocol** | EYWA DAO |
| **Finding** | MixBytes, November 2024, AuditVault 44338 |
| **Vulnerable code** | `notifyReward` pays `s_votesByPool`, and `reset` reverts at `ZeroEntry` |
| **Harm** | The gauge receives 1000. Live voting power is 0, and reset cannot clear the weight. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`s_votesByPool[pool]` is increased by the locked amount and is not reduced when the lock expires. Reward distribution reads that stored weight. After expiry `getVotesByTokenId` is 0, so `reset` hits `ZeroEntry` and nobody can zero the weight.

A lock of 1000 whose end is already past still has `s_votesByPool` of 1000. `notifyReward` transfers 1000 to the gauge. The live weight is 0. The reset call reverts and the stored 1000 remains.

## The vulnerable code

```solidity
uint256 weight = s_votesByPool[m_pool];
// @> VULN: s_votesByPool[m_pool] is not cleared when the lock expires.
reward.transfer(m_pool, weight);
```

```solidity
if (m_votesForPool == 0) {
    // @> VULN: live votes are 0, so the stored pool weight can never be cleared.
    revert ZeroEntry();
}
```

`m_votesForPool` is `getVotesByTokenId`, which returns 0 once `block.timestamp >= lockEnd`.

## Root cause

Votes are a stored sum, not a per-epoch checkpoint. Expiry changes the escrow's live power and does not write `s_votesByPool`. The only cleaners are `vote`, `poke`, and `reset`, and those refuse a zero live weight. An expired lock therefore keeps its pool in the reward index forever.

## Preconditions

The lock amount is 1000 and `lockEnd` is already behind the block timestamp, so this is the post-expiry state in one block. The reward pot holds 1000. No second timestamp.

## Attack walkthrough

1. Create the lock with end 0. `getVotesByTokenId` is 0.
2. `vote` adds the locked 1000 into `s_votesByPool`. The stored weight does not read the live vote.
3. `notifyReward` transfers 1000 to the gauge.
4. `fairWeight` is 0.
5. `reset` reverts. `s_votesByPool` is still 1000.

## Diagrams

```mermaid
flowchart TD
    A["Lock of 1000 is already expired"] --> B["s_votesByPool stays 1000"]
    B --> C["VULN: notifyReward pays the gauge 1000"]
    C --> D["Live weight is 0"]
    D --> E["reset hits ZeroEntry"]
    E --> F["Stored 1000 cannot be cleared"]
```

## Impact

The gauge is paid 1000 reward that a live vote of 0 should not direct. Because reset cannot clear the weight, the next distribution does it again.

## Remediation

Pay and store votes per epoch from the live escrow power, and allow a zero live vote to clear `s_votesByPool` instead of reverting.

## Fix

**Vote with live escrow power and count each pool's votes only for the epoch they are cast in.**
`vote()` records `escrow.getVotesByTokenId` (0 once the lock has expired) instead of the locked
amount, and the pool's stored weight is tagged with the epoch it was cast in: `notifyReward` pays
it only during that epoch. The new epoch tag is an appended mapping; the existing state variables,
`reset()` and the external interface are unchanged. This models the per-epoch vote tracking EYWA
shipped after the audit (MixBytes marks the finding fixed in commit `39fba4b`).

```diff
     mapping(uint256 => address) public poolOf;
+    mapping(address => uint256) public s_epochByPool; // FIX: epoch in which s_votesByPool[pool] was cast
+    uint256 internal constant EPOCH_DURATION = 1 weeks; // FIX: votes are tracked per epoch
 
     function vote(address m_pool, uint256 tokenId) external {
-        uint256 power = escrow.locked(tokenId);
+        uint256 power = escrow.getVotesByTokenId(tokenId); // FIX: live voting power, 0 once the lock has expired
         if (power == 0) revert ZeroEntry();
         poolOf[tokenId] = m_pool;
+        uint256 epoch = block.timestamp / EPOCH_DURATION; // FIX: a vote counts only for the epoch it is cast in
+        if (s_epochByPool[m_pool] != epoch) (s_epochByPool[m_pool], s_votesByPool[m_pool]) = (epoch, 0);
         s_votesByPool[m_pool] += power;
     }
 
     function notifyReward(address m_pool) external {
-        uint256 weight = s_votesByPool[m_pool];
-        // @> VULN: s_votesByPool[m_pool] is not cleared when the lock expires.
+        uint256 weight = s_epochByPool[m_pool] == block.timestamp / EPOCH_DURATION ? s_votesByPool[m_pool] : 0;
+        // FIX: only votes cast in the current epoch direct rewards; a vote from an earlier epoch has lapsed.
         reward.transfer(m_pool, weight);
     }
```

**Why it stops the exploit.** The PoC's run has an already-expired lock cast its locked 1000 as
the gauge's weight, which `notifyReward` then pays out. With the fix the vote reads the lock's live
power, which is 0, so `vote()` reverts `ZeroEntry`: no weight is stored, the 1000 reward is never
sent and the gauge receives 0. In the finding's real sequence (vote while the lock is live, then
let it expire) the weight is paid in its own epoch and lapses at the boundary; after expiry the
lock cannot vote again, so the pool gets nothing from it. `reset()` still refuses a zero live vote,
but there is no longer a stale weight that needs clearing.

**Provenance.** MixBytes recommended tracking votes per epoch and marks the finding fixed in commit
`39fba4b` of EYWA's private GitLab, which is not publicly readable
([report](https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#4-s_votesbypoolm_pool-persists-indefinitely-leading-to-rewards-allocation-after-lock-expiry)).
EYWA's [EscrowVoteManagerV1 documentation](https://docs.eywa.fi/developer-documentation/guide-for-developers/technical-documentation-for-eywa-dao-smart-contracts/escrowvotemanagerv1)
describes the shipped design: votes are kept in `s_votesByEpochAndPool`, keyed by epoch start, and
recast through `vote`/`poke`. The patch models that design in the PoC's reduced manager with a
one-week epoch. It pays the current epoch's votes, where the real contract pays the previous
epoch's. The live-power read matches the audited contract, whose `_vote` already used
`getVotesByTokenId`; the PoC's reduction read the locked amount to fit vote and expiry into one block.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards.sol](patch/src/test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards.sol);
[test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards_patch.sol](test/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_expired_lock_still_directs_1000` (control, original code) | PASS: gauge reward 1000, live weight 0, stored weight 1000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts `ZeroEntry`; gauge reward 0, stored weight 0 |
| `test_patched_expiredVoteStopsDirectingRewards` (vote while live, then expire) | PASS: 1000 paid in the vote's epoch; two epochs later, after expiry, the next 1000 stays in the manager and re-voting reverts `ZeroEntry` |
| `test_patched_liveVotesStillDirectRewards` (functionality) | PASS: locks of 600 and 400 give the gauge 1000; the next epoch pays nothing until a re-vote, which pays 600 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the vote's live-power read that returns 0.

## How to reproduce

```bash
cd 44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44338-s-votesbypoolm-pool-persists-indefinitely-leading-to-rewards.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md
- Audited commit `29465033f28c8d3f09cbc6722e08e44f443bd3b2`, `contracts/EscrowVoteManagerV1.sol`. Audit window started 14 Nov 2024.
