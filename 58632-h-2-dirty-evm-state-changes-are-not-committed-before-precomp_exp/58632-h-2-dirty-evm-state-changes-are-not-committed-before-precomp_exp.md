# ZetaChain: a dirty ZETA transfer is staked again because the precompile does not commit

> **Vulnerability classes:** vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp.md -->
<!-- date: 2025-04 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 ZETA is transferred to 0xdead and the same 100 ZETA is staked. The two balances sum to 200 |
| **Vulnerable contract** | `ZetaBank.stake` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Staking precompile reads Cosmos state before the dirty EVM transfer is committed |

## TL;DR

A Solidity transfer of 100 ZETA to `0xdead` updates only the EVM balance. The staking precompile then delegates 100 from the Cosmos balance, which still shows the old 100. The end-of-transaction commit copies the EVM balances over Cosmos, so `0xdead` keeps 100 and the delegation of 100 remains. One funding of 100 becomes 200 of claims. Committing before the stake makes Cosmos show 0, and the stake reverts.

## Background

Sherlock's April 2025 ZetaChain cross-chain contest, issue 329 (H-2), reported by berndartmueller and stonejiajia. ZetaChain precompile `Run` does not commit the EVM statedb before it executes Cosmos SDK code. `stateDB.SubBalance` in the staking method does not reject an underflow, so it does not repair the split. The team acknowledged the issue and did not fix it in that round. This reduction keeps the two ledgers, the uncommitted transfer, the stake, and the final overwrite.

## The vulnerable code

```solidity
function stake(uint256 amount) external {
    // @> VULN: stake spends the Cosmos balance without committing the dirty EVM transfer first
    cosmosBalance[msg.sender] -= amount;
    delegated[msg.sender] += amount;
    share.mint(msg.sender, amount);
}
```

`transfer` only edits `evmBalance`. `commit` runs after the stake and sets `cosmosBalance` from `evmBalance`, which does not remove `delegated`.

## Root cause

Cosmos and the EVM each keep a balance, and the precompile reads the Cosmos one while the EVM one is still dirty. The later commit makes the EVM view win for liquid balances and leaves the Cosmos delegation in place.

## Preconditions

- The contract is funded with 100 ZETA, recorded on both ledgers.
- It transfers the entire 100 to `0xdead` in the same transaction as the stake.
- No commit runs between the transfer and the stake.

## Attack walkthrough

1. Both ledgers show 100.
2. The transfer sets the EVM balance to 0 and `0xdead` to 100. Cosmos still shows 100.
3. `stake(100)` subtracts the Cosmos balance and mints 100 shares.
4. Commit copies the EVM balances. `0xdead` has 100 on Cosmos. The staker's Cosmos balance is 0. Delegation stays 100.
5. Dead balance plus delegation is 200.
6. The control commits first. Cosmos shows 0, `stake` reverts, and only the 100 at `0xdead` exists.

## Diagrams

```mermaid
flowchart TD
    A["Both ledgers start at 100 ZETA"] --> B["Transfer to 0xdead updates only the EVM balance"]
    B --> C["VULN stake delegates 100 from the stale Cosmos balance"]
    C --> D["Commit copies EVM balances. 0xdead keeps 100"]
    D --> E["Delegation of 100 remains. Claims sum to 200"]
    B --> F["Control commits before stake"]
    F --> G["Cosmos shows 0. Stake reverts. Only 100 exists"]
```

## Impact

`0xdead` holds 100 ZETA and the staker holds 100 stake shares, from a single 100 ZETA funding. The extra 100 is the delegation that Cosmos allowed before it learned about the transfer. The control commits first, the stake reverts, no shares are minted, and `0xdead` holds the only 100.

## Remediation

Commit the dirty EVM state to the Cosmos bank before the staking precompile reads or spends a balance, which is the mitigation described on issue 329.

## Fix

**Commit the dirty EVM balance before the staking precompile spends the Cosmos one.** `stake()`
now starts with `commit(msg.sender)`, so the Cosmos ledger sees any transfer made earlier in the
same transaction, and it debits `evmBalance` together with `cosmosBalance`. `commit` becomes
`public` so `stake()` can call it; its selector and behaviour are unchanged. No state variable is
added, removed or reordered.

```diff
     function stake(uint256 amount) external {
-        // @> VULN: stake spends the Cosmos balance without committing the dirty EVM transfer first
+        commit(msg.sender); // FIX: commit the dirty EVM state before the Cosmos side reads it
         cosmosBalance[msg.sender] -= amount;
+        evmBalance[msg.sender] -= amount; // FIX: mirror the spend in the EVM view (the precompile's SubBalance)
         delegated[msg.sender] += amount;
         share.mint(msg.sender, amount);
     }
 
-    function commit(address who) external {
+    function commit(address who) public {
         cosmosBalance[who] = evmBalance[who];
         cosmosBalance[DEAD] = evmBalance[DEAD];
     }
```

**Why it stops the exploit.** The attack needs `stake(100)` to spend a Cosmos balance of 100 after
the EVM transfer to `0xdead` has already spent it. With the fix, `stake()` commits first: the
contract's Cosmos balance becomes 0 and `0xdead`'s becomes 100. The subtraction of 100 then
underflows (Panic 0x11) and the whole `run()` reverts, so nothing is delegated, no shares are
minted, and the 100 ZETA is not counted twice. The EVM debit closes the other half of the split: an
honest stake followed by the end-of-transaction commit no longer writes the staked coins back to
the Cosmos balance.

**Provenance.** The fix follows the mitigation on
[Sherlock issue 329](https://github.com/sherlock-audit/2025-04-zetachain-cross-chain-judging/issues/329):
commit the EVM state before the Cosmos SDK precompile code runs, as Evmos does with
`stateDB.CommitWithCacheCtx()` in
[precompiles/common/precompile.go](https://github.com/evmos/evmos/blob/0402a01c9036b40a7f47dc2fc5fb4cfae019f5f1/precompiles/common/precompile.go#L95-L99).
ZetaChain acknowledged the issue and did not fix it in that round. In August 2025 it replaced
Ethermint with the Cosmos EVM module ([zeta-chain/node PR 3991](https://github.com/zeta-chain/node/pull/3991)),
which also removed its own stateful-precompile tests and bindings. No targeted fix commit for this
issue was found. In this model, "commit the EVM state" is `commit(msg.sender)`. The added EVM
debit is the model's version of the `stateDB.SubBalance` call the real precompile already makes
for contract callers. The model's `stake()` left that call out, and without it the patched
contract would still create coins on an honest stake.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp.sol](patch/src/test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp.sol);
[test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp_patch.sol](test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_double_spends_100_zeta` (control, original code) | PASS: 100 at `0xdead` plus 100 staked, 200 from 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic 0x11; 0 delegated, 0 shares, nothing at `0xdead` |
| `test_patched_stakeAfterFullTransferReverts` (functionality) | PASS: after transferring all 100 to `0xdead`, staking even 1 wei reverts |
| `test_patched_stakeAfterPartialTransferConservesZeta` (functionality) | PASS: transfer 30, stake 70, commit: 70 delegated, 30 at `0xdead`, 0 liquid, total 100 |
| `test_patched_honestStakeKeepsLedgersInStep` (functionality) | PASS: stake 40 of 100: 60 liquid on both ledgers before and after the commit, 40 delegated |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bank. "Go to the fix" stops on the `commit(msg.sender)` call that
now runs before the Cosmos balance is spent.

## How to reproduce

```bash
cd 58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp_exp
forge test -vv
```

`test_exploit_double_spends_100_zeta` asserts 100 at `0xdead`, 100 staked, and a sum of 200. `test_control_commit_before_stake_delegates_nothing` asserts the stake reverts, delegation stays 0, and `0xdead` holds the only 100. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp.md
- Sherlock issue 329: https://github.com/sherlock-audit/2025-04-zetachain-cross-chain-judging/issues/329
- Staking precompile: https://github.com/sherlock-audit/2025-04-zetachain-cross-chain/blob/main/node/precompiles/staking/method_stake.go#L63-L70
