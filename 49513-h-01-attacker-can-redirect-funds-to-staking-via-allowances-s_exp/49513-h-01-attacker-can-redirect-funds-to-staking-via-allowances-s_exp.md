# Beraji KO: `deligateStake` pulls 1000 from a victim allowance into staking

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Beraji KO |
| **Finding** | Shieldify H-01, AuditVault 49513 |
| **Vulnerable code** | `StakingKo.deligateStake` |
| **Harm** | An attacker calls `deligateStake` for a victim who has approved the staking contract and pulls 1000 KO into staking. The control requires the caller to be that account, so the attacker is rejected and the victim keeps 1000 until the victim stakes it |
| **Chain** | local synthetic |

## TL;DR

`deligateStake` does `safeTransferFrom(_account, address(this), _amount)`. `_account` comes from the caller. After a user or the owner approves `StakingKo`, anyone can front-run the intended call and stake that allowance. Here the victim approves 1000 and the attacker stakes it. The tokens land in staking and the stake is credited to the victim, who did not choose the lock. The control reverts unless `msg.sender == _account`. The victim's own call then stakes the remaining 1000.

## The vulnerable code

```solidity
require(_amount != 0, "amount = 0");
Pool storage pool = pools[_poolId];
// @> VULN: from is the caller-supplied _account, so any open allowance is staked by anyone
pool.stakingToken.safeTransferFrom(_account, address(this), _amount);
```

The fix uses the caller's funds, or requires the caller to be `_account`.

## Root cause

The allowance is granted to the staking contract, and `transferFrom` spends it as the staking contract no matter who called `deligateStake`. Nothing binds the caller to `_account`. An open approval for a later `stake`, `createReward`, or `depositRewardAmount` can be consumed as a stake instead.

## Preconditions

The victim holds 2000 KO and approves both staking contracts for 1000. The attacker is a different address. The amount is 1000. `run()` does not warp.

## Attack walkthrough

1. Mint 2000 KO to the victim and approve `StakingKo` for 1000.
2. The attacker calls `deligateStake(victim, 1000)`.
3. `safeTransferFrom` moves 1000 from the victim into staking and credits `staked[victim]`.
4. The same call against the control reverts with `not owner`. The victim still holds 1000.
5. The victim calls `deligateStake` for itself. The owner check passes and the remaining 1000 is staked.

## Diagrams

```mermaid
flowchart TD
    A["Victim approves StakingKo for 1000"] --> B["Attacker calls deligateStake with account = victim"]
    B --> C["VULN: transferFrom pulls the victim, not the caller"]
    C --> D["1000 KO lands in staking and is credited to the victim"]
    D --> E["Control requires msg.sender == account"]
    E --> F["Attacker call reverts and the victim keeps 1000"]
    F --> G["Victim stakes that 1000 itself"]
```

## Impact

1000 KO that the victim approved for a later action is staked by the attacker. The victim has to wait out the lock before those tokens can be used as rewards or as the stake the victim actually wanted. The control does not move the allowance unless the victim is the caller, and that owner call does stake 1000.

## Fix

**Pull the staked tokens from the caller, not from the beneficiary.** `deligateStake` now calls
`safeTransferFrom(msg.sender, address(this), _amount)`. `_account` still names who is credited with
the stake, so staking on someone's behalf keeps working, paid with the caller's own tokens. That is
the only change: storage layout and the function's interface are as before.

```diff
         require(_amount != 0, "amount = 0");
         Pool storage pool = pools[_poolId];
-        // @> VULN: from is the caller-supplied _account, so any open allowance is staked by anyone
-        pool.stakingToken.safeTransferFrom(_account, address(this), _amount);
+        // FIX: the caller pays; _account only receives the stake, so no one else's allowance is spent
+        pool.stakingToken.safeTransferFrom(msg.sender, address(this), _amount);
         staked[_poolId][_account] += _amount;
     }
```

**Why it stops the exploit.** The attack relies on `deligateStake` spending the victim's open
allowance to StakingKo. With the fix the same call `deligateStake(victim, 0, 0, 1000, 0, 0, "")`
tries to take 1000 KO from the attacker's contract, which holds no KO and has approved nothing, so
the token's `transferFrom` reverts with `from` and `run()` is rolled back: StakingKo receives 0 KO
and no stake is credited to the victim. Replaying the attacker's call on the same pre-attack state,
the victim keeps its 2000 KO and its 1000 allowance to StakingKo is not spent.

**Provenance.** Shieldify's recommendation for H-01: when staking on behalf of someone, use the
caller's funds. Its text says to use `msg.value`, a slip for `msg.sender` (the staking token is an
ERC-20). The team marked the finding Fixed, but the report lists no fixes-review commit and the
Beraji-Labs/staking-ko repository is no longer public, so the shipped code could not be checked.
The patch follows the recommendation rather than the PoC's control contract (which requires
`msg.sender == _account`), because the recommendation keeps delegated staking possible.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s.sol](patch/src/test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s.sol);
[test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s_patch.sol](test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attackerStakesTheVictimsAllowance` (control, original code) | PASS: StakingKo takes 1000 KO from the victim and credits it as the victim's stake |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `from`; StakingKo holds 0 KO; the replayed attacker call leaves the victim with 2000 KO and its 1000 allowance |
| `test_patched_selfAndDelegatedStakeStillWork` (functionality) | PASS: a self-stake of 1000 and a 2000 stake for a beneficiary are credited and paid by the caller; the beneficiary's own 1000 KO is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed StakingKo. "Go to the fix" stops on the transfer that now pulls from
the caller and reverts.

## How to reproduce

```bash
cd 49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s_exp
forge test -vv
```

`run()` does not warp. StakingKo ends holding 1000 of the victim's KO. The control staking receives 1000 only from the victim's own call.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s.md
- Shieldify Beraji-KO review: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beraji-KO-Security-Review.md
- Reviewed tree: https://github.com/Beraji-Labs/staking-ko/blob/290103f27365cc419fe0a934feaf5f18e6e12d3a/contracts/StakingKo.sol
