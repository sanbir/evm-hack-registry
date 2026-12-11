# A seller installs an OnChainLab executor before listing and drains 5 ETH after the buyer takes the NFT

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by.md -->
<!-- date: 2026-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 ETH moved from the sold lab to the seller. The buyer's state snapshot never changes |
| **Vulnerable contract** | `OnChainLab.executeFromExecutor` |
| **Attacker EOA** | `0x0000000000000000000000000000000000065951` (the seller) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Pre-listing executor survives the NFT sale and is invisible to `state` |

## TL;DR

`installModule` does not bump `state`, and `executeFromExecutor` does not check that the NFT owner is still the account that installed the module. The seller installs a drain executor, the buyer reads an unchanged `state` of 5, the NFT is transferred, and the executor still sends the lab's 5 ETH to the seller. Binding the executor to the installer makes the same call revert and leaves the 5 ETH in the lab.

## Background

Cyfrin's May 2026 Molecule OnChainLab review. A lab is an NFT-bound account. Marketplaces are told to snapshot `state` so a buyer can see if the account was mutated after listing. Five of the mutating paths bump that counter. Installing an executor and calling it are not among them, and the executor is not cleared when the NFT moves.

## The vulnerable code

```solidity
function executeFromExecutor(address to, uint256 value, bytes calldata) external {
    require(executorInstalled[msg.sender], "not executor");
    // @> VULN: executeFromExecutor does not bump state and does not check the NFT owner, so a pre-listing executor still drains
    asset.transfer(to, value);
}
```

`installModule` sets `executorInstalled[module] = true` and returns. `state` stays at the listing value. After `transferNft`, `nftOwner` is the buyer, and the executor call still succeeds.

## Root cause

The marketplace signal and the execution check are both missing the same fact: an executor installed by the seller is still authorized after the seller no longer owns the NFT.

## Preconditions

- The seller owns the lab and can install an executor module.
- The lab holds 5 ETH, which is what the buyer expects to receive.
- The buyer treats an unchanged `state` as "the account was not touched."

## Attack walkthrough

1. `state` is 5. The seller funds the lab with 5 ETH.
2. The seller installs the drain executor. `state` is still 5.
3. The NFT is transferred to the buyer. `state` is still 5.
4. The seller's executor calls `executeFromExecutor` and transfers the 5 ETH to the seller.
5. The lab balance is 0. The buyer's snapshot never moved.
6. The control bumps `state` on install and reverts the executor once the owner changes. The 5 ETH stays in the lab.

## Diagrams

```mermaid
flowchart TD
    A["Seller funds the lab with 5 ETH. state is 5"] --> B["installModule stores the drain executor and does not bump state"]
    B --> C["The NFT is transferred to the buyer. state is still 5"]
    C --> D["VULN: executeFromExecutor transfers the 5 ETH to the seller"]
    D --> E["The buyer owns an empty lab and the snapshot never changed"]
    B --> F["Control records the installer and bumps state"]
    F --> G["Control reverts the executor after the sale and the lab keeps 5 ETH"]
```

## Impact

The seller receives 5 ETH. The buyer holds the NFT and an empty account, and every read of `state` still returns the pre-listing value. The control leaves the 5 ETH in the lab and reverts the post-sale executor call.

## Remediation

Increment `state` in `installModule` and `executeFromExecutor`. Store the NFT owner at install time and revert `executeFromExecutor` when the current owner is no longer that installer.

## Fix

**Bind each executor to the NFT owner at install time and bump state on install and execute.**
This is the fix Molecule shipped ([onchainlabs commit ee4592b2](https://github.com/moleculeprotocol/onchainlabs/commit/ee4592b20dde2042d700d8bc45d7a93d2be2a6a0)),
reduced to this model: `installModule` and `executeFromExecutor` increment `state`,
`installModule` records the current NFT owner for the module, and `executeFromExecutor` reverts
with `ExecutorOwnerMismatch` when the owner has changed since the install. The new
`ownerAtInstall` mapping is appended after `executorInstalled`, so the existing storage layout and
the external functions are unchanged.

```diff
     mapping(address => bool) public executorInstalled;
+    mapping(address => address) public ownerAtInstall; // FIX: NFT owner when the executor was installed
+    error ExecutorOwnerMismatch();
 
     function installModule(uint256 moduleType, address module, bytes calldata) external {
         require(moduleType == MODULE_TYPE_EXECUTOR, "type");
         require(msg.sender == nftOwner, "owner");
+        state++; // FIX: installing a module is visible in state
         executorInstalled[module] = true;
+        ownerAtInstall[module] = nftOwner; // FIX: bind the executor to the current owner
     }
 
     function executeFromExecutor(address to, uint256 value, bytes calldata) external {
+        state++; // FIX: every executor call is visible in state
         require(executorInstalled[msg.sender], "not executor");
-        // @> VULN: executeFromExecutor does not bump state and does not check the NFT owner, so a pre-listing executor still drains
+        if (nftOwner != ownerAtInstall[msg.sender]) revert ExecutorOwnerMismatch(); // FIX: owner changed since install
         asset.transfer(to, value);
     }
```

**Why it stops the exploit.** The drain needs the seller's executor to still be authorized after
the NFT has moved to the buyer. With the fix, `installModule` records the seller as
`ownerAtInstall` and moves `state` from 5 to 6, so a buyer comparing against the listing snapshot
would see the install. After `transferNft`, `nftOwner` is the buyer, so the executor's
`executeFromExecutor` call reverts with `ExecutorOwnerMismatch` before `asset.transfer` runs. The
revert unwinds `run()`, so the seller receives 0; run step by step, the buyer's lab keeps its
5 ETH. A new owner can reinstall an executor, which binds it to them.

**Provenance.** Molecule's commit ee4592b2 (verified by Cyfrin) has three parts: `state++` at the
top of `installModule`, `uninstallModule`, `executeFromExecutor` and `invalidateNonce`;
`ownerAtInstall = signer()` stored in `ExecutorConfig` and checked in `executeFromExecutor`; and
moving the trusted-attester set from the per-account registry slot to the beacon. This model has
no `uninstallModule`, `invalidateNonce` or registry, so the patch applies the state bumps on install
and execute and the owner binding. The real fix packs `ownerAtInstall` into the existing
`ExecutorConfig` struct; the model keeps a `bool` mapping, so the binding is a separate mapping
appended at the end of the layout.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by.sol](patch/src/test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by.sol);
[test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by_patch.sol](test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_prelisting_executor_drains_buyer` (control, original code) | PASS: the seller holds 5 ETH, the lab is empty, `state` stays 5, the buyer owns the NFT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ExecutorOwnerMismatch`; the seller holds 0 and the install and sale are rolled back |
| `test_patched_stateMovesAndBuyerKeepsAssets` (same steps one by one) | PASS: the install moves `state` from 5 to 6, the post-sale drain reverts, the buyer's lab keeps 5 ETH |
| `test_patched_ownerExecutorStillWorks` (functionality) | PASS: the installing owner's executor pays out 2 ETH; after the sale the buyer reinstalls it and it pays out 3 ETH; `state` goes from 5 to 9 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed lab. "Go to the fix" stops on the owner check in
`executeFromExecutor` that now reverts.

## How to reproduce

```bash
cd 65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by_exp
forge test -vv
```

`test_exploit_prelisting_executor_drains_buyer` asserts the seller holds 5 ETH, the lab is empty, and `state` did not move. `test_control_executor_dies_when_owner_changes` asserts the fixed executor reverts and the lab keeps 5 ETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-05-12-cyfrin-molecule-onchainlab-v2.0.md
