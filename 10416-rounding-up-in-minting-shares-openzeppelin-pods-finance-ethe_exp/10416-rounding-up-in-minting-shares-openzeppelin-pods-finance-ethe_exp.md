# Pods `mulDivUp` mints 1 share for 1 wei and it withdraws 9900990099009900990 assets

> **Vulnerability classes:** vuln/arithmetic/rounding-direction

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe.md -->
<!-- date: 2022-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Pods Finance |
| **Finding** | OpenZeppelin, AuditVault 10416 |
| **Vulnerable code** | `BaseVault._processDeposit` |
| **Harm** | 1 extra share, redeemed for 9900990099009900990 assets |
| **Chain** | local synthetic |

## TL;DR

Queued deposits mint shares with `mulDivUp`. The vault holds 1000e18 assets and 100 shares, so 1 wei of assets is worth 0 shares if rounded down. Rounding up mints 1 share. Redeeming it pays `(1000e18 + 1) / 101 = 9900990099009900990` assets. The round-down control mints 0 shares and withdraws nothing.

## The vulnerable code

```solidity
// @> VULN: mulDivUp mints a whole share for 1 wei when the share price is above 1
uint256 shares = currentAssets == 0 || supply == 0 ? assets : assets.mulDivUp(supply, currentAssets);
```

`mulDivUp(1, 100, 1000e18)` is `(1 * 100 + 1000e18 - 1) / 1000e18 = 1`.

## Root cause

Share price is 10e18 assets per share. A 1-wei deposit is a fraction of a share. Rounding that fraction up donates a full share, which is then redeemable against the existing assets.

## Preconditions

`totalSupply` is 100 and `currentAssets` is 1000e18. The attacker queues a 1-wei deposit. No role is required.

## Attack walkthrough

1. The attacker deposits 1 wei.
2. `_processDeposit` rounds `1 * 100 / 1000e18` up to 1 share. Round-down is 0.
3. That share is minted.
4. `redeem(1)` pays 9900990099009900990 assets.

## Diagrams

```mermaid
flowchart TD
    A["Vault has 1000e18 assets and 100 shares"] --> B["Attacker queues 1 wei"]
    B --> C["VULN: mulDivUp mints 1 share"]
    C --> D["Round-down would mint 0"]
    D --> E["Redeem pays 9900990099009900990 assets"]
```

## Impact

One extra share is created for 1 wei and withdrawn for 9900990099009900990 assets, taken from the other shareholders. The control mints 0 shares and the attacker withdraws 0.

## Remediation

Round share minting down (`mulDivDown` / integer division), so a deposit smaller than one share mints nothing.

## Fix

**Round queued-deposit shares down instead of up.** `_processDeposit` computes the shares of a
queued deposit with plain integer division, `(assets * supply) / currentAssets`, instead of
`mulDivUp`. Only that line changes: the storage layout, the interface and `redeem` are as before.
This is the fix Pods Finance shipped
([yield-contracts PR #46](https://github.com/pods-finance/yield-contracts/pull/46), commit
[a211420](https://github.com/pods-finance/yield-contracts/commit/a21142092006acbe9c67fcd6993bf2b9591f26aa)).

```diff
     function _processDeposit(DepositEntry memory depositEntry, uint256 currentAssets) internal {
         uint256 supply = totalSupply();
         uint256 assets = depositEntry.amount;
-        // @> VULN: mulDivUp mints a whole share for 1 wei when the share price is above 1
-        uint256 shares = currentAssets == 0 || supply == 0 ? assets : assets.mulDivUp(supply, currentAssets);
+        // FIX: round shares down, as Pods did in PR #46: a deposit worth less than one share mints 0
+        uint256 shares = currentAssets == 0 || supply == 0 ? assets : (assets * supply) / currentAssets;
         lastShares = shares;
         _mint(depositEntry.owner, shares);
     }
```

**Why it stops the exploit.** The attack needs the 1-wei deposit to mint a whole share. With the
fix, `1 * 100 / 1000e18` is 0, so no share is minted and supply stays 100. The exploit's check
that it holds the extra share reverts with `extra share`, the run is rolled back, nothing is
redeemed and the vault keeps all 1000e18 assets.

**Provenance.** OpenZeppelin recommended rounding down when minting vault shares. Pods changed
`assets.mulDiv(supply, currentAssets, Math.Rounding.Up)` to `Math.Rounding.Down` in
`BaseVault._processDeposit`. The PoC's library has only `mulDivUp`, so the patch writes the
round-down division inline on the same line. The same commit also makes `withdraw()` round its
share amount up; this PoC does not call `withdraw()`, so that part is not included.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe.sol](patch/src/test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe.sol);
[test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe_patch.sol](test/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_wei_mints_a_share` (control, original code) | PASS: 1 wei mints 1 share, redeemed for 9900990099009900990 assets |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `extra share`; vault keeps 1000e18 assets, attacker holds 0; a 1-wei deposit mints 0 shares |
| `test_patched_depositMintsFairSharesAndRedeems` (functionality) | PASS: 10e18 mints 1 share and redeems for 10e18; 25e18 mints 2 shares (rounded down from 2.5) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the share calculation that now rounds down.

## How to reproduce

```bash
cd 10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/10416-rounding-up-in-minting-shares-openzeppelin-pods-finance-ethe.md
- OpenZeppelin: https://blog.openzeppelin.com/pods-finance-ethereum-volatility-vault-audit-1/
- Audited line: https://github.com/pods-finance/yield-contracts/blob/9389ab46e9ecdd1ea1fd7228c9d9c6821c00f057/contracts/vaults/BaseVault.sol#L392
