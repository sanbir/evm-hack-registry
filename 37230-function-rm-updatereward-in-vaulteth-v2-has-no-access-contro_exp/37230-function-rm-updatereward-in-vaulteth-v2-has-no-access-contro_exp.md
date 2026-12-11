# TRZN — RM_UpdateReward has no access control

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/access-control/missing-auth

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_exp.sol](test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any caller sets the claimable reward to **1000** and takes the vault's reward tokens |
| **Protocol** | TRZN `VaultETH_V2.RM_UpdateReward` |
| **Vulnerable code** | `reward = newReward` with no caller check |
| **Bug class** | Missing risk-manager authorization |
| **Finding** | Zokyo — TRZN Finance · id 37230 |
| **Report** | [Zokyo TRZN Finance, 12 Jan 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-12-TRZN%20Finance.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro.md) |
| **Status** | The report says the issue was resolved. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`RM_UpdateReward` is named for the risk manager. The stored risk manager is `0xbeef`. The function does not read `msg.sender`. A caller sets `reward` to **1000**, the vault's entire balance, and `claim` transfers it. The same call on a function that requires the risk manager reverts, and the **1000** tokens stay. `run()` does not warp.

## The vulnerable code

```solidity
function RM_UpdateReward(uint256 newReward) external {
    // @> VULN: RM_UpdateReward has no risk-manager check
    reward = newReward;
}
```

## Root cause

The report says any user can call a function that is supposed to be limited to risk managers. The reward value is what `claim` pays out of the vault.

## Preconditions

- The vault holds **1000** reward tokens funded for stakers.
- The caller is not the risk manager.

## Attack walkthrough

1. `RM_UpdateReward(1000 ether)` writes `reward`.
2. `claim` copies `reward`, zeroes it, and transfers **1000** tokens to the caller.
3. The vault balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["Caller is not the risk manager"] --> B["RM_UpdateReward writes 1000"]
  B --> C["claim reads that reward"]
  C --> D["1000 tokens transfer to the caller"]
  D --> E["Vault balance is 0"]
```

## Impact

Stakers lose the **1000** reward tokens. The caller did not stake and is not the risk manager.

## Remediation

Require `msg.sender` to be the risk manager before writing `reward`.

## Fix

**Require the risk manager in RM_UpdateReward.** `RM_UpdateReward` now starts with
`require(msg.sender == riskManager, "risk")`, so only the vault's stored risk manager can set the
reward that `claim` pays. The function body, `claim`, the storage layout and the external
interface are unchanged.

```diff
     function RM_UpdateReward(uint256 newReward) external {
-        // @> VULN: RM_UpdateReward has no risk-manager check
+        require(msg.sender == riskManager, "risk"); // FIX: only the risk manager may set the reward
         reward = newReward;
     }
```

**Why it stops the exploit.** The attack needs an outside caller to write `reward = 1000 ether`
before calling `claim`. With the fix, the Exploit's `RM_UpdateReward(1000 ether)` call compares
`msg.sender` (the Exploit) with `riskManager` (`0xbeef`) and reverts with `"risk"`. `run()` reverts
with it: `reward` stays 0, `claim` never runs, and the vault keeps all **1000** reward tokens.

**Provenance.** Zokyo's [TRZN Finance report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-12-TRZN%20Finance.md)
recommends checks so unexpected addresses cannot call `RM_UpdateReward`; a second finding in the
same report ("Missing access control check") recommends `assert(hasRole(RISK_MANAGER, msg.sender));`.
Both are marked Resolved, but the report links no fix commit and the TRZN source is not public, so
this patch follows the recommendation. The PoC's vault models the risk manager as a single stored
address, so the role check becomes `msg.sender == riskManager`, the same check as the PoC's own
`VaultETH_V2Fixed` control. The Exploit deploys the vault with `riskManager = 0xbeef`, not
itself, so the check holds in this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro.sol](patch/src/test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro.sol);
[test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_patch.sol](test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_anyone_sets_reward_and_claims_the_vault` (control, original code) | PASS: the Exploit sets `reward` to 1000 and claims; vault balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `"risk"`; `reward` 0, `claimed` 0, the vault keeps 1000 tokens, the Exploit holds 0 |
| `test_patched_nonRiskManagerCannotSetReward` | PASS: a direct call from another account reverts with `"risk"`; `reward` unchanged |
| `test_patched_riskManagerUpdatesRewardAndClaimPays` | PASS: `0xbeef` sets the reward to 100, a staker's `claim` receives 100, 900 stay in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the new risk-manager check in
`RM_UpdateReward`, where the call reverts.

## How to reproduce

```bash
cd evm-hack-registry/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_exp
forge test -vv
```

## Sources

- AuditVault finding 37230
- Zokyo, TRZN Finance, 12 January 2024, `VaultETH_V2.RM_UpdateReward`
