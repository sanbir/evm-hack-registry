# Perennial Vault — settling the zero address inflates global assets

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/fee-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Perennial |
| **Finding** | Sherlock 2023-07 H-5, AuditVault 24303 |
| **Vulnerable code** | `Vault._settle` / `Checkpoint.toAssetsLocal` / `Vault._saveContext` |
| **Harm** | Global assets recorded as 780 instead of 760. Alice and Bob are paid 970 instead of 980. 20 USD stays locked. |
| **Chain** | local synthetic |

## TL;DR

The vault's global account is stored at `address(0)`. `settle` is permissionless, and it loads that account as both the global and the local account when the caller passes `address(0)`. The global loop deducts the full keeper fee. The local settlement then deducts only `keeper / count` from the same redemption, and `_saveContext` stores the local account after the global one. The smaller fee sticks. Global assets are too high, the next checkpoint underprices shares, and the difference is left in the vault.

## The vulnerable code

```solidity
function toAssetsGlobal(Checkpoint memory self, UFixed6 shares) internal pure returns (UFixed6) {
    return _withoutKeeperGlobal(self, self.shares.isZero() ? shares : _toAssets(self, shares));
}

function toAssetsLocal(Checkpoint memory self, UFixed6 shares) internal pure returns (UFixed6) {
    // @> VULN: keeper/count, not the full keeper. settle(address(0)) runs this on the global redemption.
    return _withoutKeeperLocal(self, self.shares.isZero() ? shares : _toAssets(self, shares));
}
```

`_withoutKeeperGlobal` subtracts `checkpoint.keeper`. `_withoutKeeperLocal` subtracts `checkpoint.keeper / checkpoint.count`.

```solidity
function _saveContext(Context memory context, address account) private {
    _accounts[address(0)].store(context.global);
    _accounts[account].store(context.local); // overwrites address(0) when account is address(0)
    _checkpoints[context.currentId].store(context.currentCheckpoint);
}
```

The merged fix skips the local settlement and the local store when `account == address(0)`, and writes the global account last.

## Root cause

`_loadContext` always reads `_accounts[address(0)]` into `context.global`, then reads `_accounts[account]` into `context.local`. Those are separate memory copies. For any normal user, `processGlobal` updates the global copy with `toAssetsGlobal` / `toSharesGlobal`, and `processLocal` updates that user's copy with `toAssetsLocal` / `toSharesLocal`. The per-user fee is `keeper / count` so the users split one settlement fee.

When `account` is `address(0)`, the local copy is the global account. `processLocal` therefore applies the per-user fee to the whole pending redemption (and the whole pending deposit, through `toSharesLocal`). `_saveContext` writes `context.global` and then `context.local` into the same slot, so the local numbers replace the global ones. Global assets, and global shares whenever the checkpoint has a deposit, come out higher than they should because a smaller keeper fee was deducted.

## Preconditions

The vault already has shares and a positive asset value, so conversions are not at par. At least two orders share one checkpoint, so `count > 1` and `keeper / count` is smaller than `keeper`. The underlying market has settled, so `Mapping.ready` is true and `settle` will process the checkpoint. Anyone can call `settle`.

## Attack walkthrough

1. Alice and Bob each hold 1,000 shares. The vault holds 2,000 USD. Price is 1.
2. Both queue a redemption of 400 shares in the same checkpoint. `count` is 2. The keeper fee is 40, and it is paid out to the keeper. Vault balance is 1,960.
3. The attacker calls `settle(address(0))`.
4. `processGlobal` runs `toAssetsGlobal(800)`. Par conversion is 800, then the full keeper fee of 40 is removed. Global assets in memory are 760.
5. `processLocal` runs `toAssetsLocal(800)` on the zero-address copy. The fee removed is `40 / 2 = 20`. Assets in that copy are 780.
6. `_saveContext` stores 760, then stores 780 over it. The global account's assets are 780.
7. Alice and Bob settle as themselves. Each local account is credited 380, which is the correct per-user amount (`400 - 20`). They claim 380 each. Global assets fall from 780 to 20. Nobody holds those 20. Vault balance is 1,200, and 1,200 shares remain.
8. They redeem the remaining 600 shares each. The new checkpoint snapshots `balance - global.assets = 1200 - 20 = 1180` against 1,200 shares. Each 600-share redemption pays 590.
9. Alice's balance is 970. Bob's is 970. The vault still holds 20 USD, and the global account still shows 20 claimable assets that no user can withdraw.

The control uses the patched save: `settle(address(0))` leaves global assets at 760. The same exit pays Alice and Bob 980 each, and the vault balance ends at 0. The keeper still receives 40.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each redeem 400 shares in one checkpoint"] --> B["Keeper fee is 40 and count is 2"]
    B --> C["Anyone calls settle on the zero address"]
    C --> D["processGlobal records 760 assets after the full keeper fee"]
    D --> E["toAssetsLocal subtracts only 20 and records 780"]
    E --> F["VULN: local save overwrites global assets with 780"]
    F --> G["Each later 600-share redeem pays 590 instead of 600"]
    G --> H["20 USD stays locked and the zero address still shows 20 claimable"]
```

## Impact

Global assets are 20 too high immediately after the zero-address settle (780 instead of 760). That phantom claimable is subtracted from the next checkpoint's asset snapshot, so each depositor's remaining 600 shares pay 590 instead of 600. Together they receive 1,940 of the 1,960 left after the real keeper fee, and 20 USD is stuck in the vault. A checkpoint that also contains deposits inflates global shares through `toSharesLocal` by the same keeper gap. The attacker does not receive the tokens. Later redeemers are underpaid, and the shortfall is not withdrawable.

## Remediation

Do not run the local settlement for `address(0)`, and do not store `context.local` into that slot. Write the global account after any local store so a zero-address local copy cannot replace `processGlobal`. That is the fix in equilibria-xyz/perennial-v2#86.

## Fix

**Skip the per-user fee when settling the global account.** `settle(address(0))` still runs the global loop, which subtracts the full keeper fee, then returns before `processLocal`. The local account is loaded and stored only when it is not `address(0)`, and the global account is written last. Storage layout and the external interface are unchanged. This is the fix Perennial shipped ([perennial-v2#86](https://github.com/equilibria-xyz/perennial-v2/pull/86)).

```diff
     function settle(address account) public {
         Context memory context = _loadContext(account);
-        _settle(context);
+        _settle(context, account);
         _saveContext(context, account);
     }

     function _touch(address account, UFixed6 depositAssets, UFixed6 redeemShares, UFixed6 claimAssets) private {
         Context memory context = _loadContext(account);
-        _settle(context);
+        _settle(context, account);
         _checkpoint(context);
         context.global.update(context.currentId, claimAssets, redeemShares, depositAssets, redeemShares);
         context.local.update(context.currentId, claimAssets, redeemShares, depositAssets, redeemShares);
         context.currentCheckpoint.update(depositAssets, redeemShares);
         if (!depositAssets.isZero()) asset.pull(account, UFixed6.unwrap(depositAssets));
         if (!claimAssets.isZero()) asset.push(account, UFixed6.unwrap(claimAssets));
-        // Update-path save. settle() uses the audited _saveContext below.
-        _accounts[address(0)] = context.global;
-        _accounts[account] = context.local;
-        _checkpoints[context.currentId] = context.currentCheckpoint;
+        // Update path uses the same save as settle (perennial-v2#86).
+        _saveContext(context, account);
     }

     /// Audited _settle. Global loop, then one local settlement.
-    function _settle(Context memory context) private {
+    /// address(0) is the global account: settle it, and do not run the per-user fee on it.
+    function _settle(Context memory context, address account) private {
         // settle global positions
         while (
             context.global.current > context.global.latest && _ready[context.global.latest + 1]
         ) {
             ...
             _checkpoints[newLatestId] = context.latestCheckpoint;
         }

+        // FIX: perennial-v2#86. The global account has no local fee share.
+        if (account == address(0)) return;

         // settle local position
         if (context.local.current > context.local.latest && _ready[context.local.current]) {
             ...
         }
     }

     function _loadContext(address account) private view returns (Context memory context) {
+        // FIX: a zero-address local copy is the global account. Leave local empty.
+        if (account != address(0)) context.local = _accounts[account];
         context.global = _accounts[address(0)];
-        context.local = _accounts[account];
         context.latestCheckpoint = _checkpoints[context.global.latest];
     }

-    /// Audited save order: global, then local. internal so the control can override it.
+    /// Local first, and only for a real account, then the global account. perennial-v2#86.
     function _saveContext(Context memory context, address account) internal virtual {
+        // FIX: the global write is last, so a zero-address local copy cannot replace it.
+        if (account != address(0)) _accounts[account] = context.local;
         _accounts[address(0)] = context.global;
-        // FIX (perennial-v2#86): store local only when account != address(0), and store global last.
-        _accounts[account] = context.local;
         _checkpoints[context.currentId] = context.currentCheckpoint;
     }
```

**Why it stops the exploit.** Alice and Bob each redeem 400 shares into one checkpoint. The keeper fee is 40 and `count` is 2. `settle(address(0))` still runs `processGlobal`, which records 760 assets. It returns before `processLocal`, so the 780 figure (`40 / 2` deducted from the same 800-share redemption) is never stored. Alice and Bob, settled as themselves, still receive 380 each. The next checkpoint prices the remaining 1,200 shares against the full 1,200 assets left in the vault, and each 600-share redemption pays 600. The exploit requires 590, so `run()` reverts with `exit claims` and the vault is left holding 0. The same steps on the patched vault pay Alice 980 and Bob 980, the keeper still receives 40, and the vault balance ends at 0.

**Provenance.** Sherlock's recommendation on [judging issue 62](https://github.com/sherlock-audit/2023-07-perennial-judging/issues/62) was only to store the local account before the global one. The merged pull request also skips the local load and the local settlement when `account` is `address(0)`. The patch follows that pull request. The synthetic `_touch` had inlined the old save; it now calls `_saveContext`, which is the path `update` uses in the shipped vault. `settle(address(0))` still completes the global loop.

**Verified with Foundry.** The patched copy is [patch/src/test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting.sol](patch/src/test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting.sol). [test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting_patch.sol](test/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting_patch.sol) runs the same `Exploit` against it.

```bash
cd 24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_settle_inflates_assets_and_locks_funds` (control, original code) | PASS: global assets 780, Alice 970, Bob 970, 20 USD locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `exit claims`; vault balance 0, no phantom claimable |
| `test_patched_zeroSettlePaysDepositorsInFull` (honest exit) | PASS: global assets 760 after `settle(address(0))`; Alice 980, Bob 980, vault 0, keeper 40 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the return in `_settle` that skips the local settlement of `address(0)`.

## How to reproduce

```bash
cd 24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/24303-h-5-vaultsol-settleing-the-0-address-will-disrupt-accounting.md
- Sherlock judging issue: https://github.com/sherlock-audit/2023-07-perennial-judging/issues/62
- Audited vault: https://github.com/sherlock-audit/2023-07-perennial/blob/main/perennial-v2/packages/perennial-vault/contracts/Vault.sol
- Audited checkpoint: https://github.com/sherlock-audit/2023-07-perennial/blob/main/perennial-v2/packages/perennial-vault/contracts/types/Checkpoint.sol
- Fix: https://github.com/equilibria-xyz/perennial-v2/pull/86
