# Reward claim reentrancy pays twice — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/state-update
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.md -->
<!-- date: 2023-10 -->

**AuditVault finding:** `35121` · `H-8: Malicious users can steal reward tokens via re-entrancy attack`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Reward claim reentrancy pays twice |
| **Protocol** | [[Notional]] Leveraged Vaults: Pendle PT and Vault Incentives |
| **Finding** | AuditVault #35121 |
| **Report** | [https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging](https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses a vulnerability in which malicious users can steal reward tokens through a re-entrancy attack. The vulnerability is caused by a function that updates account rewards during the redemption of vault shares. The function does not properly check for re-entrancy, allowing an attacker to repeatedly claim reward tokens and receive more than they are entitled to. This can result in the theft of reward tokens from the vault and other shareholders. The vulnerability is valid and has been accepted for resolution with a high severity rating.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Guard the reward claim with nonReentrant.** `claim()` takes a reentrancy lock before it
calls the receiver and releases it once the reward is booked; nothing else in the reduction
changes (the lock is a new `bool` appended after the last state variable, the interface is the
same), except that the comment above the callback no longer carries the `@>` vulnerability
marker. This is the fix Notional shipped
([leveraged-vaults commit 610b190](https://github.com/notional-finance/leveraged-vaults/commit/610b190a6f208403828d91c8ced8d7c4dad75c9f),
PR #96): `claimAccountRewards` and `claimRewardTokens` became `nonReentrant`.

```diff
 contract Rewarder { uint256 public reward=100; uint256 public payouts; bool public claimed;
-    function claim(address receiver) external { require(!claimed,"claimed");
-        // @> external transfer/callback happens before the account reward state is updated
+    bool private _entered; // FIX: reentrancy lock, appended after the last state variable
+    modifier nonReentrant() { require(!_entered, "ReentrancyGuard: reentrant call"); _entered = true; _; _entered = false; }
+    function claim(address receiver) external nonReentrant { require(!claimed,"claimed"); // FIX: nonReentrant
+        // the callback still runs before the reward state is updated; the nonReentrant lock refuses a nested claim
         IRewardReceiver(receiver).onReward(); claimed=true; payouts+=reward; }
 }
```

**Why it stops the exploit.** The attack needs a second `claim()` from inside the `onReward()`
callback, while the first claim has not yet set `claimed` or added to `payouts`. With the fix the
first claim still holds the lock at that point, so the nested call reverts with
`ReentrancyGuard: reentrant call`. The revert unwinds the callback, the first claim and `run()`:
`payouts` stays 0 and `claimed` stays false, instead of 200 paid out for a 100 entitlement. A
normal claim pays 100 once and releases the lock.

**Provenance.** Sherlock issue
[#64](https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/64) recommended a
reentrancy guard on `claimAccountRewards`; Notional fixed it in PR #96 and the Lead Senior Watson
signed off the fix. In the original code the outer call (`updateAccountRewards`, during a vault
exit) and the re-entered call (`claimAccountRewards`) are different functions; the reduction has
one `claim()` that plays both roles, so that function gets the guard. Notional inherited
OpenZeppelin's `ReentrancyGuard`; this folder only has `forge-std`, so the patch writes the same
guard as an inline modifier with OpenZeppelin v4's revert message.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.sol](patch/src/test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.sol);
[test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy_patch.sol](test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the re-entrant claim pays twice, `payouts` = 200 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ReentrancyGuard: reentrant call`; `payouts` = 0, `claimed` = false |
| `test_patched_honestClaimPaysOnce` (functionality) | PASS: an honest receiver is paid 100 once; a second claim reverts with `claimed`, so the lock was released |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Rewarder. "Go to the fix" stops in the Rewarder's nested `claim()`
(the inner call frame that reverts), where the `nonReentrant` check on line 7 refuses the
re-entrant call. The exploit creates the Rewarder at run time and the Playground has no source map
for it, so the Source pane keeps the calling line in `onReward()` highlighted; the fix's lines are
6-8 of the same file.

## How to reproduce

```bash
cd evm-hack-registry/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.md)
- [https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging](https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging)
- [Synthetic test](test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.sol)

*Reference: https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging*
