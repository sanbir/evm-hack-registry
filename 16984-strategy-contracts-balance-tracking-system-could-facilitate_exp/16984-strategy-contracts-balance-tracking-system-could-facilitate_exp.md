# Base/reward token alias inflates `burnForBase` — reward-accounting theft

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-validation
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16984-strategy-contracts-balance-tracking-system-could-facilitate.md -->
<!-- date: 2021-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Burners receive reward funding as if it were base principal |
| **Vulnerable contract** | `Strategy.burnForBase` / `setRewardsToken` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `RewardToken` and `Strategy` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-06 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Reward token may equal base token |

## TL;DR

`burnForBase` pro-rates the entire base-token balance. If rewards use the same token as base, reward funding is counted as principal and a burner receives 150 for 100 strategy tokens.

## Background

Yield V2's ERC20Rewards inheritance assumes the reward token is distinct from base, liquidity, fyToken, and strategy tokens. The reviewed setter lacked that identity check.

## The vulnerable code

```solidity
withdrawal = base.balanceOf(address(this)) * burnt / totalSupply; // @> includes rewards
```

## Root cause

Configuration permits the reward token to alias base, so balance-based withdrawal cannot distinguish principal from reward reserves.

## Preconditions

- An administrator sets `rewardsToken == base`.
- Reward tokens are funded before strategy tokens are burned.

## Attack walkthrough

1. `Exploit` configures the same token as base and rewards.
2. The strategy holds 100 principal plus 50 reward tokens.
3. Burning 100 strategy tokens pays 150; the `Proof` event is at [output.txt:393](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Base principal 100] --> C[Strategy balance 150]
    B[Reward funding 50] --> C
    C --> D[burnForBase pro-rates all 150]
    D --> E[Burner receives excess 50]
```

## Remediation

Reject reward-token aliases at configuration time and track principal/reserve balances separately before calculating redemptions.

## Fix

**Reject the base token as the Strategy's reward token.** `setRewardsToken` now requires the new
reward token to differ from `base`. The check replaces the PoC's `// @>` marker comment, so no line
numbers move; the storage layout, `burnForBase` and the external interface are unchanged.

```diff
     constructor(RewardToken base_) { base = base_; }
     function setRewardsToken(RewardToken token) external {
-        // @> No check prevents the reward token from being the base token.
+        require(address(token) != address(base), "rewards token is base"); // FIX: no base alias
         require(address(rewardsToken) == address(0), "already set");
         rewardsToken = token;
     }
```

**Why it stops the exploit.** `burnForBase` pro-rates the Strategy's whole base balance, so the
attack needs reward funding to sit in that balance. That only happens when the reward token is
the base token. With the fix, the exploit's `setRewardsToken(token)` call, made with the token it
also passed as `base`, reverts with `rewards token is base`, and `run()` reverts with it. The
Strategy is never seeded with 100 principal plus 50 reward tokens in one balance, and the
150-for-100 payout and the `Proof` event never happen.

**Provenance.** This is Trail of Bits' short-term recommendation for TOB-YP2-010: check that the
reward token is not the base token, liquidity token, fyToken or strategy token. This model has only
one of those tracked tokens (base), so the patch checks base. Yield did not ship a check: the
[report's](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf) Detailed Fix
Log marks the finding Partially fixed, and the response
([strategy-v2 commit 1a9db0a](https://github.com/yieldprotocol/strategy-v2/commit/1a9db0a286283b0f1c65362cf30365a7965a9cca))
only adds a docstring to `setRewardsToken` warning against reward tokens whose balance the contract
tracks. The model's `seed` helper mints its reward amount in the base token whatever the reward
token is. The functionality test therefore seeds no rewards in base and funds the rewards in a
separate token.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16984-strategy-contracts-balance-tracking-system-could-facilitate.sol](patch/src/test/16984-strategy-contracts-balance-tracking-system-could-facilitate.sol);
[test/16984-strategy-contracts-balance-tracking-system-could-facilitate_patch.sol](test/16984-strategy-contracts-balance-tracking-system-could-facilitate_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `burnForBase` pays 150 for 100 strategy tokens; `Proof(paidOut: 150, principal: 100)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `rewards token is base`; no `Proof` event; a direct `setRewardsToken(base)` also reverts and the reward token stays unset |
| `test_patched_distinctRewardTokenAndBurnStillWork` (functionality) | PASS: a distinct reward token is accepted once (a second call reverts `already set`); burning 100 strategy tokens pays exactly the 100 base principal; the 50 reward tokens stay in the Strategy |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the exploit's `setRewardsToken` call,
which now reverts.

## How to reproduce

```bash
cd evm-hack-registry/16984-strategy-contracts-balance-tracking-system-could-facilitate_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16984-strategy-contracts-balance-tracking-system-could-facilitate.md)
- [Trail of Bits Yield V2 review](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf)
- [Synthetic test](test/16984-strategy-contracts-balance-tracking-system-could-facilitate.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf*
