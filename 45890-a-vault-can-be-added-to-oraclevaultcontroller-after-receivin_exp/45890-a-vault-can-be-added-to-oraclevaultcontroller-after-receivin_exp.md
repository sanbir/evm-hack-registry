# Vaultcraft: addVault prices a non-empty vault at 1 and a depositor takes 50 assets

> **Vulnerability classes:** `vuln/oracle/price-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50 assets taken from the depositor who funded the vault before it was registered |
| **Vulnerable contract** | `OracleVaultController.addVault` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Share price forced to 1 after deposits |

## TL;DR

`addVault` sets the oracle price to 1e18 so the first update does not pause the vault. It does not require the vault to be empty. A vault with 200 assets and 100 shares is priced at 1. A deposit of 100 assets mints 100 shares instead of 50 and redeems 150. The new depositor gains 50 assets.

## The vulnerable code

```solidity
function addVault(address vault) external {
    highWaterMarks[vault] = 1e18;
    oracle.setPrice(vault, address(ERC4626(vault).asset()), 1e18, 1e18); // @> VULN: price is forced to 1e18 even when the vault already holds assets
}
```

The review says to revert when the vault already holds assets.

## Root cause

The price write is a constant. It is not `totalAssets * 1e18 / totalShares`, and it is not guarded by `totalAssets == 0`.

## Preconditions

- The vault already holds 200 assets against 100 shares.
- The owner calls `addVault` after that seed.
- A later depositor mints against the oracle price and redeems against the real asset ratio.

## Attack walkthrough

1. The vault is seeded at 2 assets per share.
2. `addVault` writes 1e18.
3. 100 assets mint 100 shares.
4. Redeeming those shares returns 150 assets.

## Diagrams

```mermaid
flowchart TD
    A["Vault holds 200 assets and 100 shares"] --> B["VULN addVault writes price 1e18"]
    B --> C["100 assets mint 100 shares"]
    C --> D["100 shares redeem 150 assets"]
    D --> E["Depositor gains 50 assets"]
```

## Impact

The depositor who funded the vault before registration loses 50 assets to the next depositor. Any vault added after it has a non-1 exchange rate is mispriced the same way.

## Remediation

Revert in `addVault` when `totalAssets` is not zero, or set the price from the current exchange rate instead of the constant 1e18.

## Fix

**Refuse to add a vault that already holds assets.** `addVault` gains one check,
`require(ERC4626(vault).totalAssets() == 0, "vault not empty")`, before it writes the 1e18
watermark and start price. Nothing else changes: the owner check, the storage layout and the
interface are as before.

```diff
     function addVault(address vault) external {
         require(msg.sender == owner, "owner");
+        require(ERC4626(vault).totalAssets() == 0, "vault not empty"); // FIX: the 1e18 start price is only right for an empty vault
         highWaterMarks[vault] = 1e18; // STORY: watermark
         oracle.setPrice(vault, address(ERC4626(vault).asset()), 1e18, 1e18); // @> VULN: price is forced to 1e18 even when the vault already holds assets
     }
```

**Why it stops the exploit.** The harm needs the 1e18 price on a vault that is really worth
2e18 per share (200 assets, 100 shares). With the fix `addVault` reads `totalAssets()`, gets
200e18, and reverts with `vault not empty` before any price is written. The whole run is rolled
back: no deposit at the fake price, no redeem, the depositor keeps its 100 assets, the vault keeps
all 200, and the earlier depositor's 100 shares still claim them. A vault added while empty starts
at 1e18 as intended.

**Provenance.** This is Zokyo's recommendation (check that the vault holds no assets, revert if
it does). VaultCraft marked the finding Acknowledged and published no fix: the
`OracleVaultController` and `OracleVaultControllerV2` ABIs in
[Popcorn-Limited/vaultcraft](https://github.com/Popcorn-Limited/vaultcraft/tree/main/lib/constants/abi)
keep `addVault(address)` unchanged, and the contract source is not public. The other option in
the Remediation section, pricing the vault from its current exchange rate, would also remove the
bug, but it would not do what the 1e18 start is for (a known first price so the first keeper
update does not pause the vault); the empty-vault check keeps that design.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin.sol](patch/src/test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin.sol);
[test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin_patch.sol](test/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_late_addVault_mints_extra_shares` (control, original code) | PASS: 100 assets mint 100 shares, redeem 150e18; oracle price 1e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `vault not empty`; depositor keeps 100e18, vault keeps 200e18 assets and 100e18 shares, no price or watermark written |
| `test_patched_addEmptyVaultThenDeposit` (functionality) | PASS: an empty vault is added at 1e18; 100 and 40 assets mint 100 and 40 shares and redeem exactly 100 and 40 |
| `test_patched_onlyOwnerCanAdd` (functionality) | PASS: a non-owner still reverts with `owner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed controller. "Go to the fix" stops on the new `totalAssets() == 0`
check that reverts.

## How to reproduce

```bash
cd 45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45890-a-vault-can-be-added-to-oraclevaultcontroller-after-receivin.md

- Zokyo Vaultcraft report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-12-31-VaultCraft.md
- The finding file has no genome frontmatter. The report marks the issue High and Acknowledged.
