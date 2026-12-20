# Entangle Trillion — missing Stargate allowance blocks LP deposits

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.md -->
<!-- date: 2024-02 -->

> **Vulnerability classes:** vuln/logic/missing-allowance · vuln/dependency/unsafe-external-call · vuln/dos/frozen-funds

> **Reproduction:** Fully local, cheatcode-free synthetic. Run `forge test -vvv` in this folder.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Entangle Trillion |
| Finding | AuditVault 51370 |
| Impact | High |
| Reproduction | Local synthetic; no mainnet fork |
| Vulnerable contract | See `test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol` |
| Compiler | Solidity 0.8.24 |

## TL;DR

StargateSynthChef deposits LP by asking the Stargate staking contract to pull tokens from the chef, but it never approves that spender. Every fresh deposit fails at transferFrom unless an unrelated approval already exists.

## Vulnerable code

The minimized contract preserves the report’s blamed operation with an `@> VULN` marker in [the synthetic](test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol).

## Root cause

depositLP passes the amount straight into lpStaking.deposit. The staking contract calls transferFrom against the chef, which has a zero allowance because depositLP never performs the needed approve.

## Preconditions

The relevant protocol integration is configured and holds the affected asset or retained message. No privileged bypass beyond the intended caller is required for the demonstrated broken path.

## Attack walkthrough

The local run seeds 100 LP in the chef and calls depositLP. The transferFrom revert is caught and the test proves that the staking contract received zero LP and the chef still holds all 100.

## Diagrams

```mermaid
flowchart TD
    A["MasterChef
depositLP 100 LP
Chef never approves Staking
transferFrom reverts
LP cannot enter farm"] --> B["undefined"]
    B --> C["undefined"]
    C --> D["undefined"]
    D --> E["undefined"]
```

## Impact

The synthetic ends with an on-chain `require` proving the report’s concrete harm, rather than merely proving a function can be called.

## Remediation

Before calling lpStaking.deposit, approve the LP token for the staking contract (using a safe allowance-reset pattern where needed) and test the zero-allowance deployment state.

## Fix

**Approve Stargate staking to pull LP before depositLP.** `depositLP` now calls `pool.LPToken.approve(address(lpStaking), lpAmount)` and then `lpStaking.deposit`. Storage layout and the rest of the interface are unchanged. This is the fix Entangle recorded for Halborn #51370 ([commit 5f18e630](https://github.com/Entangle-Protocol/entangle-lsd-protocol/commit/5f18e6300960b56ca262cb6569120824c203853d)): the team solved the finding by calling `approve`.

```diff
- function depositLP(uint32 poolId,uint256 lpAmount) external onlyMaster { if(lpAmount==0) revert(); Pool memory pool=pools[poolId]; lpStaking.deposit(pool.stargateLPStakingPoolID,lpAmount); // @> VULN: Chef has not approved lpStaking to pull its LP.
+ function depositLP(uint32 poolId,uint256 lpAmount) external onlyMaster { if(lpAmount==0) revert(); Pool memory pool=pools[poolId]; pool.LPToken.approve(address(lpStaking),lpAmount); lpStaking.deposit(pool.stargateLPStakingPoolID,lpAmount); // FIX: approve lpStaking so it can pull the chef's LP.
```

**Why it stops the exploit.** The recorded run seeds 100 LP on the chef with a zero allowance and calls `depositLP(1, 100)`. On the original chef, staking's `transferFrom` reverts with `allowance`, `run()` catches that, and the chef still holds 100. With the approve in place, staking pulls the 100 LP and `depositLP` returns. `run()` then hits `require(depositBlocked, "missing allowance did not block")` and reverts, rolling the successful deposit back with the PoC's assertion. Called without that assertion, the same patched chef moves the 100 LP from the chef to staking.

**Provenance.** Halborn recommended checking allowance and approving before the deposit. The finding's remediation plan says Entangle solved it by calling `approve`, and cites commit `5f18e630`. That GitHub repository currently returns 404, so the verbatim commit diff could not be retrieved. Halborn's write-up also says to approve the Stargate router; `LPStaking.deposit` pulls from `msg.sender`, so the spender is `lpStaking`, matching the remediation plan and the PoC's own FIX comment. The patch applies that approve on the reduced `depositLP`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol](patch/src/test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol); [test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor_patch.sol](test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `depositLP` is blocked, the chef still holds 100 LP, staking holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `missing allowance did not block`; after the revert the chef still holds 100; a direct `depositLP(1, 100)` then moves 100 LP to staking |
| `test_patched_depositLPMovesLpToStaking` (deposit still works) | PASS: 40 then 60 LP farm from a zero-allowance start; a non-master call reverts `master`; amount 0 reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed chef. "Go to the fix" stops on the `approve` that lets staking pull the LP.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor_exp
forge test -vvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.md)
- [Halborn assessment](https://www.halborn.com/audits/)
- Reduced local source: [test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol](test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol)
