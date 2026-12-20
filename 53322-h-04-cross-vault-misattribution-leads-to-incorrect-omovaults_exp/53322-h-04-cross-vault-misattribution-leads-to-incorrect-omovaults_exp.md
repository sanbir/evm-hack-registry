# OmoVault totalAssets counts positions that belong to another vault

> **Vulnerability classes:** vuln/logic/asset-valuation · vuln/defi/share-price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | `totalAssets` reports 200. This vault's cash plus its own positions is 140. The other vault's 60 is inside the total |
| **Vulnerable contract** | `Vault.totalAssets` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `totalAssets` adds `getPositionValue` for every position on the agent |

```mermaid
flowchart TD
    A["The vault holds 100 and the agent reports 100 of positions"] --> B["40 of those positions came from this vault and 60 from another"]
    B --> C["VULN totalAssets adds the whole 100"]
    C --> D["The reported total is 200"]
    B --> E["Control adds only this vault's 40"]
    E --> F["The reported total is 140"]
```

## TL;DR

`OmoVault.totalAssets` starts from the vault's own holdings and then adds `getPositionValue` for every registered agent. The agent holds positions opened with assets from more than one vault. The sum does not filter by vault.

Cash is 100. The agent reports 100, of which 40 belongs to this vault and 60 to another. `totalAssets` stores 200. The control adds `valueFor(1)`, which is 40, and returns 140. The overstatement is 60.

## The vulnerable code

```solidity
uint256 accountHoldings = agent.getPositionValue(address(this));
uint256 sum = vaultHoldings + accountHoldings; // @> VULN: every position on the agent is counted, including the other vault's 60
lastAssets = sum;
```

## Impact

Share price for this vault includes 60 of assets that belong to another vault's accounting. The reported total is 200 against 140.

## Fix

**Count only this vault's positions in `totalAssets`.** `totalAssets` now adds `agent.valueFor(1)` instead of `getPositionValue`. Storage layout and the external interface are unchanged. The agent still holds 100 of positions; 60 of those belong to another vault, so this vault reports 140.

```diff
         lastHoldings = vaultHoldings;
-        uint256 accountHoldings = agent.getPositionValue(address(this));
+        uint256 accountHoldings = agent.valueFor(1); // FIX: only positions opened with this vault's assets
         lastAccount = accountHoldings;
-        uint256 sum = vaultHoldings + accountHoldings; // @> VULN: every position on the agent is counted, including the other vault's 60
+        uint256 sum = vaultHoldings + accountHoldings;
```

**Why it stops the exploit.** The agent still reports 100 of positions, of which 40 belong to this vault and 60 to another. Patched `totalAssets` adds only the 40, so the quote is 140. The run then hits `require(quoted == 200 ether)` and reverts with `reports 200`. The 60 over-value marker is never minted.

**Provenance.** Pashov H-04 recommends tracking each agent position by `vaultId` and having `OmoVault.totalAssets` count only positions opened with that vault's assets ([report](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)). The PDF marks H-04 Resolved against fixes commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef`, but the GitHub trees named in the report return 404, so the shipped source cannot be inspected. This PoC already models the tracking as `Agent.valueFor(vaultId)`; the patch applies the recommendation on the vault side by reading `valueFor(1)`, matching the finding's control path.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults.sol](patch/src/test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults.sol); [test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults_patch.sol](test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_counts_the_other_vault` (control, original code) | PASS: `totalAssets` stores 200, marker credits 60 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `reports 200`; patched `totalAssets` is 140, other vault's 60 still on the agent |
| `test_patched_totalAssetsCountsOnlyThisVault` (functionality) | PASS: cash 100 plus this vault's 40 is 140 on two successive reads |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the `valueFor(1)` read that now returns 40.

## How to reproduce

```bash
cd 53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults_exp
forge test -vv
```

`test_exploit_counts_the_other_vault` asserts the stored total is 200. `test_control_counts_only_this_vault` asserts 140.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults.md
- Pashov report: Omo security review, 2025-01-25
