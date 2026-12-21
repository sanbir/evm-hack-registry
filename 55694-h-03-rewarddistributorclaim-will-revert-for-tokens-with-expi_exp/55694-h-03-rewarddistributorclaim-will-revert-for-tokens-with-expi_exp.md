# Hyperstable — `RewardsDistributor.claim` reverts once a ve lock expires and the reward stays in the distributor

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/incorrect-state-transition · vuln/logic/missing-check
>
> **Reproduction:** Local Foundry reproduction of the verbatim `claim` / `deposit_for` pair. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi.md -->
<!-- date: 2025-05 -->

## Root cause

`RewardsDistributor.claim` always forwards a non-zero reward into the voting escrow with `deposit_for`. `vePeg.deposit_for` reverts when `locked.end` is not strictly after `block.timestamp` (`"Cannot add to expired lock. Withdraw"`). `increase_unlock_time` uses the same require, so the lock cannot be extended after expiry. The claim reverts and the PEG stays in the distributor.

```solidity
if (amount != 0) {
    // @> VULN:
    IVotingEscrow(voting_escrow).deposit_for(_tokenId, amount);
    token_last_balance -= amount;
}
```

## Attack path

```mermaid
flowchart TD
    A["Two locks are funded with 1000 PEG each"] --> B["Expired lock end equals this block timestamp"]
    B --> C["claim loads that 1000 PEG"]
    C --> D["claim calls deposit_for"]
    D --> E["ve rejects the expired lock"]
    E --> F["1000 PEG remains in the distributor"]
    F --> G["The still-live lock claims and compounds"]
```

## PoC

One transaction. The expired lock's `claim` is a low-level call and reverts. The live lock's `claim` succeeds and compounds 1000 PEG into the escrow. The distributor's PEG balance is the expired 1000.

The fixed distributor pays an expired lock by transferring PEG to the owner. That control leaves the distributor at 0.

```bash
cd 55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi_exp
forge test -vv
```

## Remediation

If `locked.end <= block.timestamp`, transfer the reward to the lock owner instead of calling `deposit_for`. Hyperstable did this in commit `3012a71`.

## Fix

**Pay an expired lock's owner instead of calling deposit_for.** `claim` reads `locked.end` and, when the lock is not still open (`end > block.timestamp`), transfers the reward PEG to `ownerOf(_tokenId)`. Live locks still compound through `deposit_for`. Storage layout of `RewardsDistributor` is unchanged; the reduced `VotingEscrow` records `ownerOf` on `create_lock` so the payout has a recipient, matching vePeg.

```diff
         if (amount != 0) {
-            // @> VULN:
-            IVotingEscrow(voting_escrow).deposit_for(_tokenId, amount);
+            IVotingEscrow ve = IVotingEscrow(voting_escrow);
+            (, uint256 end) = ve.locked(_tokenId);
+            if (end > block.timestamp) {
+                ve.deposit_for(_tokenId, amount);
+            } else {
+                token.transfer(ve.ownerOf(_tokenId), amount);
+            }
             token_last_balance -= amount;
         }
```

**Why it stops the exploit.** The expired lock is created with `end == block.timestamp`, so `deposit_for` reverts with `Cannot add to expired lock. Withdraw` and the 1000 PEG stays in the distributor. With the fix, `end > block.timestamp` is false, `claim` pays the 1000 PEG to the lock owner, and the live lock still compounds. `Exploit.run` then fails `require(!expiredClaimed, "expired claim must revert")`, the run rolls back, and the Playground profit is 0 instead of 1000 PEG stuck in the distributor.

**Provenance.** 0x52 H-03 recommended paying the owner when the lock has expired; Hyperstable recorded that as fixed in [3012a71](https://github.com/hyperstable/audits/blob/main/2025/0x52/02-21/report.md). Pashov's 26 Feb 2025 review quotes that first `claim` as transferring only when `block.timestamp > locked.end`, which still calls `deposit_for` when `end == block.timestamp` ([Pashov L-01](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-02-26.md)). This PoC uses that equality. By the [19 Mar 2025 Pashov review](https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md) the protocol's `claim` deposited only when `locked.end > block.timestamp` (or the lock was perpetual) and otherwise transferred to `ve.ownerOf`. The patch uses that later condition. The Remediation note above attributes the `<=` check to `3012a71`; the published first fix used the strict `>` comparison. The reduced escrow had no `ownerOf`, so `create_lock` stores `msg.sender`. `PegToken.transfer` stands in for `safeTransfer`. Perpetual locks are not in this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi.sol](patch/src/test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi.sol); [test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi_patch.sol](test/55694-h-03-rewarddistributorclaim-will-revert-for-tokens-with-expi_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expired_lock_locks_rewards` (control, original code) | PASS: expired `claim` reverts; 1000 PEG stays in the distributor; live lock compounds to 1001 PEG |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expired claim must revert`; replaying the same claims pays 1000 PEG to the owner and leaves the distributor at 0 |
| `test_patched_expiredAndLiveClaimsStillWork` (honest claims) | PASS: expired lock pays 1000 PEG to its owner; live lock compounds to 1001 PEG |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed distributor. "Go to the fix" stops on the `end > block.timestamp` check that sends the expired lock down the owner-payout branch.

## References

- AuditVault finding 55694
- Report: https://github.com/solodit/solodit_content/blob/main/reports/0x52/2025-05-02-Hyperstable.md
