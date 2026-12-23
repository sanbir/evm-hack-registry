# Karak increaseBalance share loss — AuditVault 38492

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38492.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/arithmetic/rounding-direction · vuln/logic/reward-calculation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 38492 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/38492-karak-increase-balance-shares.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

increaseBalance rounds the minted share amount down by a factor of two.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/38492-karak-increase-balance-shares.sol](test/38492-karak-increase-balance-shares.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Price the new shares before the deposit is added to totalAssets.** In the reduced model the
halved mint is `shares += amount / 2`; the patched `increaseBalance` mints the full `amount`.
Nothing else changes: same storage layout, same function signature, same line. In the real
`NativeVault._increaseBalance` the same fix is a reorder: `convertToShares(assets)` and `_mint`
run first, `self.totalAssets += assets` after them. This is the order Karak shipped
([NativeVault.sol in Karak's Code4rena 2024-07 codebase](https://github.com/code-423n4/2024-07-karak/blob/d803024a494e3cc0566c7676900b965ac879a21e/src/NativeVault.sol#L497-L505)).

```diff
 contract Vulnerable {
-    uint256 public shares; function increaseBalance(uint256 amount) external { shares += amount / 2; }
+    uint256 public shares; function increaseBalance(uint256 amount) external { shares += amount; } // FIX: price the shares before the deposit is added to totalAssets
 }
```

The real fix, as shipped:

```diff
     function _increaseBalance(address _of, uint256 assets) internal {
         NativeVaultLib.Storage storage self = _state();
         if (assets + self.totalAssets > maxDeposit(_of)) revert DepositMoreThanMax();
-        self.totalAssets += assets;
         uint256 shares = convertToShares(assets);
         _mint(_of, shares);
+        self.totalAssets += assets;
         self.ownerToNode[_of].totalRestakedETH += assets;
         emit IncreasedBalance(self.ownerToNode[_of].totalRestakedETH);
     }
```

**Why it stops the exploit.** With `totalAssets` raised first, `convertToShares` prices the
deposit against a vault that already counts it. In the report's example (32 ETH added to a vault
holding 32 ETH and 32e18 shares) the owner gets 16e18 shares instead of 32e18, worth 21.33 ETH, a
10.67 ETH loss that goes to the existing holders. The model hard-codes that case as `amount / 2`. With
the fix the 100-unit increase in `attack()` mints 100 shares, not 50, so the exploit's check for
the halved amount fails and `success` stays false.

**Provenance.** Pashov H-04 recommends minting before increasing `totalAssets`. The report's
fixes-review commit (`karak-network/karak-restaking@0d59567`) is in a private repository, so it
could not be checked directly; Karak's later public codebase (linked above) has exactly that order.
The reduced model has no `totalAssets` or `totalSupply`, so the reorder reduces to minting `amount`
shares, the pre-deposit 1:1 rate.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38492-karak-increase-balance-shares.sol](patch/src/test/38492-karak-increase-balance-shares.sol);
[test/38492-karak-increase-balance-shares_patch.sol](test/38492-karak-increase-balance-shares_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: a 100-unit increase mints only 50 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the increase mints 100 shares; `success` is false |
| `test_patched_equalIncreasesGetEqualShares` (functionality) | PASS: 32 ETH then 32 ETH gives 32e18 then 64e18 shares (not 48e18); 1 wei is not rounded away; a zero increase mints nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. The changed line is line 7 (`Vulnerable.increaseBalance`),
marked in the Source pane. The Playground has no separate source view for the `Vulnerable` instance
the exploit creates, so "Go to the fix" stops on the `bug.increaseBalance(100)` call in `attack()`
that runs it, which now mints the full 100 shares.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38492.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/Karak-security-review-June.md
- Synthetic reduction: test/38492-karak-increase-balance-shares.sol (local reduction)

*Reference: [AuditVault finding 38492](https://github.com/Auditware/AuditVault/blob/main/findings/38492.md)*
