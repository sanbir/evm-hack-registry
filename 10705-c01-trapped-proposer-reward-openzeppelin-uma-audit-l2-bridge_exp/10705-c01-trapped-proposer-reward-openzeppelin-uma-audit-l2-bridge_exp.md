# UMA prepaid proposer reward of 100 stays trapped in the pair

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge.md -->
<!-- date: 2021-12 -->

## Key info

| | |
|---|---|
| **Protocol** | UMA Long Short Pair |
| **Finding** | OpenZeppelin C01, AuditVault 10705 |
| **Vulnerable code** | `LongShortPairCreator.createLongShortPair` |
| **Harm** | 100 collateral of proposer reward is unclaimable |
| **Chain** | local synthetic, one chain |

## TL;DR

The creator pulls `proposerReward` from the deployer into the new pair. `expire()` later pulls a second `proposerReward` from whoever expires the pair and approves only that amount to the optimistic oracle. The proposer can claim the expire-path 100. The prepaid 100 never leaves the pair, and a second claim pays 0. The control does not take the prepaid transfer. One 100 is paid to the proposer and the pair ends at 0.

## The vulnerable code

```solidity
lsp = new LongShortPair(collateral, oracle, proposerReward);
if (proposerReward > 0) {
    // @> VULN: prepaid proposer reward is pulled into the pair and never forwarded to the oracle
    collateral.safeTransferFrom(msg.sender, address(lsp), proposerReward);
}
```

`expire` only approves `proposerReward`, not the pair's whole balance:

```solidity
collateralToken.safeTransferFrom(msg.sender, address(this), proposerReward);
collateralToken.safeApprove(address(optimisticOracle), proposerReward);
```

## Root cause

Two independent transfers both intend to fund the same oracle reward. Only the second one is approved to the oracle. The first one has no withdrawal path.

## Preconditions

`proposerReward` is 100 collateral. The deployer funds creation and a caller later calls `expire`. Modeled on one chain: the creator, the pair, and the oracle are all in this transaction set. No second chain is required.

## Attack walkthrough

1. `createLongShortPair` pulls 100 from the deployer into the pair.
2. `expire` pulls another 100 and approves 100 to the oracle.
3. The oracle takes that 100. The pair balance falls from 200 to 100.
4. The proposer claims 100. A second claim returns 0.
5. The prepaid 100 is still in the pair.

## Diagrams

```mermaid
flowchart TD
    A["Creator pulls 100 into the pair"] --> B["VULN: that 100 is never approved to the oracle"]
    B --> C["expire pulls a second 100"]
    C --> D["Oracle takes only the second 100"]
    D --> E["Proposer claims 100"]
    E --> F["Prepaid 100 stays in the pair"]
```

## Impact

100 collateral of proposer reward cannot be claimed. The control skips the creator transfer, `expire` forwards its 100 to the oracle, and the proposer receives 100 with nothing left in the pair.

## Remediation

Delete the creator's `safeTransferFrom` into the pair. The reward should be taken once, on `expire`, and approved to the oracle.

## Fix

**Remove the creator's prepaid proposer-reward transfer.** `createLongShortPair` now only deploys
the pair; the reward is taken once, by `expire()`, which approves exactly that amount to the
oracle. `LongShortPair`, the storage layout and the interface are unchanged. This is the fix UMA
shipped in [PR 3523](https://github.com/UMAprotocol/protocol/pull/3523)
([commit 32d91ed](https://github.com/UMAprotocol/protocol/pull/3523/commits/32d91ed24a23f6149e408c5f6323faee1e927358)).

```diff
     function createLongShortPair() external returns (LongShortPair lsp) {
         lsp = new LongShortPair(collateral, oracle, proposerReward);
-        if (proposerReward > 0) {
-            // @> VULN: prepaid proposer reward is pulled into the pair and never forwarded to the oracle
-            collateral.safeTransferFrom(msg.sender, address(lsp), proposerReward);
-        }
+        // FIX: no prepaid transfer; expire() takes the proposer reward once and approves it to the oracle.
     }
```

**Why it stops the exploit.** The trapped 100 was the creator's transfer into the pair, which
`expire()` never approves to the oracle. With the transfer gone the pair starts at 0, `expire()`
pulls 100 and the oracle takes all of it, so the pair ends at 0 and the proposer still claims
100. The run's check that 100 is left in the pair fails with `prepaid stuck` and the run is
rolled back. Repeating the same steps outside that check, the deployer is not charged at
creation and ends with its 200 (100 paid on expire, 100 claimed back as proposer).

**Provenance.** OpenZeppelin's C01 recommendation was to remove the duplicate transfer. UMA's
commit 32d91ed in PR 3523 deletes the `if (params.proposerReward > 0) safeTransferFrom(...)` block
from `LongShortPairCreator`; commit 9bab1ff, the one the report cites, only removes the
now-stale "caller must approve `proposerReward`" NatSpec line. The patch deletes the same block
from the PoC's creator and leaves a one-line comment in its place.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge.sol](patch/src/test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge.sol);
[test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge_patch.sol](test/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_prepaid_reward_stuck` (control, original code) | PASS: proposer claims 100, the prepaid 100 stays in the pair |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `prepaid stuck`; replaying the steps, creation pulls 0, proposer paid 100, pair ends at 0, second claim 0 |
| `test_patched_createExpireClaimStillWorks` (functionality) | PASS: deployer charged 0 at creation, expirer funds 100 once, proposer receives 100, pair empty; a zero-reward pair creates and expires |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed creator. "Go to the fix" stops on the pair deployment, which is now
all `createLongShortPair` does.

## How to reproduce

```bash
cd 10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/10705-c01-trapped-proposer-reward-openzeppelin-uma-audit-l2-bridge.md
- OpenZeppelin: https://blog.openzeppelin.com/uma-audit-l2-bridges/
- Creator: https://github.com/UMAprotocol/protocol/blob/d4e7ea22159b2eed8e39d5b86ce0026ea3b8b995/packages/core/contracts/financial-templates/long-short-pair/LongShortPairCreator.sol#L112-L113
- Pair: https://github.com/UMAprotocol/protocol/blob/d4e7ea22159b2eed8e39d5b86ce0026ea3b8b995/packages/core/contracts/financial-templates/long-short-pair/LongShortPair.sol#L369-L372
