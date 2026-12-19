# Venus Prime — stale staking timestamp permits a free revocable Prime claim

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/state-update · vuln/reward-theft

> **Reproduction:** self-contained Foundry PoC with no fork, RPC, or cheatcodes. Full trace: [output.txt](output.txt). Driver: [test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_exp.sol](test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28832-h-01-primesol-user-can-claim-prime-token-without-having-any.md -->
<!-- date: 2023-09 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/governance` · `sector/staking` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · genome: `wrong-condition` · `reward-theft` · `timestamp-dependence`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an account can obtain a revocable Prime token after it has withdrawn every unit of XVS. |
| **Protocol** | [Venus](https://code4rena.com/reports/2023-09-venus) |
| **Vulnerable code** | `Prime.sol` irrevocable-token issue path |
| **Finding** | Code4rena Venus, 2023-09 · #28832 (H-01) · reporter **santipu_** |
| **Status** | Audit finding; local reduction preserves the stale-state transition. |
| **Compiler** | `^0.8.24` (local reduction) |

## TL;DR

`stakedAt` determines whether an account has waited long enough to claim a revocable
Prime token. The irrevocable `issue` branch mints the token but does not clear that
timestamp. A user can enter that branch, withdraw all XVS, burn the irrevocable
token, wait out the original clock, and then claim a revocable token while holding
no stake.

The local PoC stakes 10,000 units, issues the irrevocable token, withdraws the
entire stake, burns it, advances the local clock, and successfully claims the
revocable token. It asserts both zero staked balance and the unauthorized claim.

## The vulnerable code

```solidity
if (irrevocable) {
    _mint(true, users[i]); // @> VULN: stakedAt[users[i]] is not deleted
}
```

The revocable paths clear this eligibility timestamp. This exceptional irrevocable
path leaves it live even though the user can later own no qualifying stake.

## Root cause

Eligibility state is coupled to the stake lifecycle but is not reset on every token
state transition that invalidates the prior eligibility context. The stale timestamp
is subsequently trusted by `claim` as though the user were still staked.

## Preconditions

- A user can receive an irrevocable Prime token before the staking duration ends.
- The user can withdraw its XVS and burn or otherwise dispose of that token.
- The old `stakedAt` value passes the configured duration when claiming.

## Attack walkthrough

1. The attacker stakes, establishing `stakedAt`.
2. The protocol issues an irrevocable Prime token through the vulnerable branch.
3. The attacker withdraws all stake and burns the irrevocable token.
4. After the original delay, `claim` accepts the stale timestamp and mints a revocable token without any XVS collateral.

## Diagrams

```mermaid
flowchart TD
    A[Stake XVS and set stakedAt] --> B[Issue irrevocable Prime]
    B --> C[Timestamp remains live]
    C --> D[Withdraw all XVS and burn token]
    D --> E[Wait past original duration]
    E --> F[Claim revocable Prime with zero stake]
```

## Remediation

Clear eligibility state when issuing an irrevocable token, matching the other issuance and claim branches:

```solidity
delete stakedAt[users[i]];
_mint(true, users[i]);
```

Also test every transition that removes stake or changes token type before relying on a historic timestamp for a new privilege.

## Fix

**Clear stakedAt when a Prime holder withdraws all XVS.** `withdrawAll` now sets `stakedAt` to 0 when the caller still holds a Prime token. Storage layout and the external interface are unchanged. `issue(true)` still does not write `stakedAt`, and `claim` still reads that timestamp. This is the fix Venus shipped ([commit 9d31816](https://github.com/VenusProtocol/venus-protocol/commit/9d318165333b5ae4d2350a4b674d7d7237066642)), applied to this reduction's full-exit function because the model has no `xvsUpdated` callback.

```diff
-    function withdrawAll() external { stake[msg.sender] = 0; }
+    function withdrawAll() external { stake[msg.sender] = 0; if (tokens[msg.sender].exists) stakedAt[msg.sender] = 0; }
```

```diff
-                    // FIX: delete stakedAt[users[i]];
+                    // stakedAt stays set; withdrawAll clears it while the token exists
```

**Why it stops the exploit.** The attack deposits 10,000 ether, takes an irrevocable Prime token, withdraws the whole stake, burns that token, waits 100 days, and calls `claim`. On the patched contract the withdrawal happens while the irrevocable token still exists, so `stakedAt` becomes 0. `claim` then reverts with `IneligibleToClaim` and mints nothing. `run()` reverts with that reason, so the reverted call leaves stake 0, `stakedAt` 0, and no Prime token.

**Provenance.** Code4rena's recommendation, which the Remediation section above repeats, was `delete stakedAt` inside the irrevocable `issue` branch. Venus did not ship that. Commit 9d31816 sets `stakedAt[user] = 0` in `xvsUpdated` when a token holder is no longer eligible, and the new test "stake, issue and unstake" expects the timestamp to survive `issue(true)` and to become 0 only after the full XVS withdrawal, after which `claim` reverts `IneligibleToClaim`. The patch copies that assignment into `withdrawAll`. It does not add the older no-token branch of `xvsUpdated` (that branch already cleared `stakedAt` before this commit, and this attack still holds a token at withdrawal). Revocable `issue` and `claim` are left as they were.

**Verified with Foundry.** The patched copy is [patch/src/test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any.sol](patch/src/test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any.sol). [test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_patch.sol](test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_patch.sol) runs the same `Exploit` against it. From this folder:

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_claimsPrimeWithNoXVSStaked` (control, original code) | PASS: `stakeWhenClaimed` is 0 and a revocable Prime token exists |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `IneligibleToClaim`; stake 0, `stakedAt` 0, no token |
| `test_patched_claimAfterStakingPeriod` (honest claim) | PASS: after 90 days, revocable token minted, 10,000 ether still staked, `stakedAt` cleared by `claim` |
| `test_patched_keptStakeClaimsAfterBurn` (issue does not wipe the clock) | PASS: `stakedAt` stays 1 across `issue(true)`; after 100 days and `burn`, `claim` mints a revocable token and the 10,000 ether stake remains |
| `test_patched_fullExitClearsClockAndRestakeCanClaim` (exit, then a fresh stake) | PASS: `withdrawAll` sets `stakedAt` to 0 and the irrevocable token remains; `claim` reverts `IneligibleToClaim`; a new 10,000 ether deposit starts a new clock and a claim 90 days later succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Prime contract. "Go to the fix" stops on `withdrawAll`, where a token holder's full exit sets `stakedAt` to 0.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_exp
forge test -vvv
```

## Sources

- [AuditVault finding #28832](https://github.com/Auditware/AuditVault/blob/main/findings/28832-h-01-primesol-user-can-claim-prime-token-without-having-any.md)
- [Code4rena Venus report](https://code4rena.com/reports/2023-09-venus)

*Reference: Code4rena Venus finding H-01, curated by AuditVault.*
