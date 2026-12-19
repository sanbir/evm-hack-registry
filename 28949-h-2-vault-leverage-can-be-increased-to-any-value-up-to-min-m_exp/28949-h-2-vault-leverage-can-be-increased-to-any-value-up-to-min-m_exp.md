# maxRedeem permits leverage above the configured buffer — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/price-calculation
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.md -->
<!-- date: 2023-10 -->

**AuditVault finding:** `28949` · `H-2: Vault leverage can be increased to any value up to min margin requirement due to incorrect `maxRedeem` calculations with closable and `LEVERAGE_BUFFER``

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — maxRedeem permits leverage above the configured buffer |
| **Protocol** | [[Perennial]] |
| **Finding** | AuditVault #28949 |
| **Report** | [https://github.com/sherlock-audit/2023-10-perennial-judging](https://github.com/sherlock-audit/2023-10-perennial-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

A bug report has been identified in the Vault leverage calculations. The bug is caused by incorrect `maxRedeem` calculations with closable and `LEVERAGE_BUFFER`. This was found by panprog. The bug means that it is possible for users to increase the Vault leverage to any value up to the minimum margin requirement. This is done by redeeming an amount higher than the `closable` allows. This is done indirectly by limiting the maker limit in the underlying market. The result of this bug is that a malicious user could put the Vault at a very high leverage, breaking the important protocol invariant of not exceeding the target market leverage. This could expose users to a much higher potential of funds loss due to the high leverage and a high risk of Vault liquidation. This would cause additional loss of funds from liquidation penalties and position re-opening fees. A proof of concept was provid

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.sol.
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

**Cap the redeem by closable, not closable times the buffer.** `quote` returns the collateral that can be redeemed. While the position stays open that amount is `closable`. When `closable` covers the whole position, the cap does not apply: the caller can take the collateral and the resulting leverage is 0. `run()` still uses the report's numbers (position 100, collateral 100, closable 49, leverage 2, buffer 2) and still requires the readout to exceed `leverage * buffer`. No state variable was added or reordered.

```diff
 contract Exploit { uint256 public newLeverage; bool public harmed; event Proof(uint256 leverage);
+    /// Collateral redeemed while a position remains open. Perennial's hotfix caps this
+    /// by `closable`, not `closable * LEVERAGE_BUFFER`. A full close is not capped.
+    function quote(uint256 currentPosition, uint256 currentCollateral, uint256 closable, uint256 leverage) public pure returns (uint256 maxRedeem, uint256 resulting) {
+        if (closable >= currentPosition) return (currentCollateral, 0);
+        maxRedeem = closable;
+        uint256 newPosition = currentPosition - closable;
+        uint256 newCollateral = currentCollateral - maxRedeem;
+        resulting = newPosition * leverage / newCollateral;
+    }
     function run() external { uint256 currentPosition=100; uint256 currentCollateral=100; uint256 closable=49; uint256 leverage=2; uint256 buffer=2;
-        // @> maxRedeem is limited by closable * LEVERAGE_BUFFER, although it is a collateral delta
-        uint256 maxRedeem=closable*buffer; uint256 newPosition=currentPosition-closable; uint256 newCollateral=currentCollateral-maxRedeem; newLeverage=newPosition*leverage/newCollateral; harmed=newLeverage>leverage*buffer; emit Proof(newLeverage); require(harmed,"leverage bounded"); }
+        (, uint256 resulting) = quote(currentPosition, currentCollateral, closable, leverage); newLeverage=resulting; harmed=newLeverage>leverage*buffer; emit Proof(newLeverage); require(harmed,"leverage bounded"); }
 }
```

**Why it stops the exploit.** The vulnerable formula sets the collateral delta to `closable * buffer` (98). The position only falls by 49, to 51, so collateral left is 2 and the readout is `51 * 2 / 2 = 51`. That is above `leverage * buffer` (4): `Proof` emits 51 and `harmed` is stored. The patched cap is 49, collateral left is 51, and the readout is `51 * 2 / 51 = 2`. `require(harmed, "leverage bounded")` reverts, so `newLeverage` stays 0 and `harmed` stays false.

**Provenance.** This is the hotfix Equilibria shipped for Sherlock issue 7: [perennial-v2#156](https://github.com/equilibria-xyz/perennial-v2/pull/156) on v2.0, ported to `StrategyLib` in [perennial-v2#170](https://github.com/equilibria-xyz/perennial-v2/pull/170). Both drop `.mul(LEVERAGE_BUFFER)` on the closable amount and skip the cap when the whole position can be closed. The finding's sample instead applies the buffer to the remaining position's target collateral, which would allow leverage up to `leverage * LEVERAGE_BUFFER`. The patch follows the shipped formula. In this model collateral is already in the same units as position (both start at 100, and leverage is applied only in the readout), so the real contracts' `* price / leverage` conversion is not applied.

**Verified with Foundry.** The patched contract is [patch/src/test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.sol](patch/src/test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.sol). [test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m_patch.sol](test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m_patch.sol) runs the same `Exploit.run()` against it.

```bash
cd evm-hack-registry/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof` emits leverage 51, `harmed` stored |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `leverage bounded`; `newLeverage` stays 0 and `harmed` stays false; `quote(100, 100, 49, 2)` returns cap 49 and leverage 2 |
| `test_patched_partialAndFullRedemptions` (functionality) | PASS: redeeming 20 of 100 keeps leverage 2; redeeming 0 leaves leverage 2; position 80, collateral 100, closable 20 returns cap 20 and leverage 1; a full close returns cap 100 and leverage 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed formula. "Go to the fix" stops on `maxRedeem = closable`.

## How to reproduce

```bash
cd evm-hack-registry/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.md)
- [https://github.com/sherlock-audit/2023-10-perennial-judging](https://github.com/sherlock-audit/2023-10-perennial-judging)
- [Synthetic test](test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.sol)

*Reference: https://github.com/sherlock-audit/2023-10-perennial-judging*
