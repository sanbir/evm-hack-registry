# Bracket receives unlimited StopLimit allowance — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/missing-allowance · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.md -->
<!-- date: 2024-11 -->

**AuditVault finding:** `44375` · `H-5: attacker can drain StopLimit contract funds through Bracket contract because it gives type(uint256).max  allowance to bracket contract for input token in performUpkeep function`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Bracket receives unlimited StopLimit allowance |
| **Protocol** | [[Oku'S New Order Types Contract Contest]] |
| **Finding** | AuditVault #44375 |
| **Report** | [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses a vulnerability found in a contract called "StopLimit". The issue was discovered by a group of individuals and can be exploited by an attacker to drain funds from the contract. The vulnerability is caused by the contract giving unlimited access to another contract called "Bracket" to transfer tokens from the StopLimit contract. This can be exploited by an attacker by creating an order in the Bracket contract and then calling a function in the StopLimit contract that allows the transfer of tokens. This can be done by setting the target address to the token the attacker wants to transfer and providing the necessary transaction data. The impact of this vulnerability is that an attacker can drain almost all of the funds from the StopLimit contract. The team responsible for the contract has fixed this issue in their code. To prevent similar issues in the future, it i

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.sol.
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

**Stop giving Bracket an unlimited allowance on StopLimit's funds.** In the PoC, StopLimit's
setup stands in for `performUpkeep`'s `updateApproval`, which topped Bracket's allowance up to
`type(uint256).max`. The patched StopLimit leaves Bracket an allowance of 0 instead. That is
the only code change: storage layout and every contract's interface are unchanged, and the
`Exploit` makes the same calls (its `@>` comment is reworded).

```diff
-contract StopLimit { Token public token; constructor(Token t,address bracket){token=t; t.mint(address(this),1000); t.approve(bracket,type(uint256).max);} }
+contract StopLimit { Token public token; constructor(Token t,address bracket){token=t; t.mint(address(this),1000); t.approve(bracket,0);} } // FIX: no standing allowance for Bracket; each fill approves exactly order.amountIn and resets it to 0
 contract Bracket { Token public token; constructor(Token t){token=t;} function drain(StopLimit stop,uint256 n) external { token.transferFrom(address(stop),msg.sender,n); } }
 contract Exploit { bool public harmed; event Proof(uint256 stolen);
     function run() external { Token t=new Token(); Bracket b=new Bracket(t); StopLimit s=new StopLimit(t,address(b));
-        // @> token.approve(address(bracket), type(uint256).max) in performUpkeep
+        // FIX: StopLimit leaves Bracket no allowance (was type(uint256).max in performUpkeep)
         b.drain(s,1000); harmed=t.balanceOf(address(this))==1000; emit Proof(t.balanceOf(address(this))); require(harmed,"allowance limited"); }
```

**Why it stops the exploit.** The attack uses Bracket's attacker-controlled call
(`Bracket.drain` here, the `target`/`txData` call in `Bracket.performUpkeep` in the real code) to
run `token.transferFrom(StopLimit, attacker, 1000)`. Bracket can only spend StopLimit's tokens
through the allowance StopLimit gave it. With the fix that allowance is 0, so `require(a>=n)` in
`transferFrom` reverts with empty data and `run()` reverts with it. StopLimit keeps all 1000
tokens and the attacker gets nothing.

**Provenance.** The Sherlock judging thread
([issue #700](https://github.com/sherlock-audit/2024-11-oku-judging/issues/700)) records that Oku
fixed this in [gfx-labs/oku-custom-order-types PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1).
There `StopLimit.performUpkeep` drops `updateApproval` and instead sets Bracket's allowance to 0,
calls `safeIncreaseAllowance(address(BRACKET_CONTRACT), order.amountIn)` for the fill, and sets it
back to 0 after `fillStopLimitOrder`. That matches the finding's mitigation: approve only what the
fill needs. The PoC has no `performUpkeep` or fill, only the approval in StopLimit's setup, so the
patch keeps what Oku's fix leaves between upkeeps: an allowance of 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.sol](patch/src/test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.sol);
[test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac_patch.sol](test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Bracket pulls all 1000 tokens out of StopLimit to the attacker, `Proof(1000)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: Bracket's allowance is 0; `drain` and `run()` revert with empty data; StopLimit keeps 1000, attacker 0, `harmed` false |
| `test_patched_exactOrderHandoffStillWorks` (exact-amount hand-off) | PASS: StopLimit approves exactly 250 for one order, Bracket moves those 250, the allowance is then 0 and the other 750 cannot be pulled |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed StopLimit. "Go to the fix" stops on the drain call in `run()` as
its revert comes back.

## How to reproduce

```bash
cd evm-hack-registry/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.md)
- [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging)
- [Synthetic test](test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.sol)

*Reference: https://github.com/sherlock-audit/2024-11-oku-judging*
