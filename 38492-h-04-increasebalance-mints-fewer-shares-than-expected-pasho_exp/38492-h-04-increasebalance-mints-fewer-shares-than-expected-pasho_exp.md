# Karak: _increaseBalance mints shares after the deposit is already in totalAssets

> **Vulnerability classes:** `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice pays 32 ETH and receives shares worth 21.333 ETH. The existing shareholder extracts 10.666 ETH |
| **Vulnerable contract** | `NativeVault._increaseBalance` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (existing shareholder) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Share price is read after the new assets are added |

## TL;DR

The vault starts at 32 ETH and 32 shares, a 1:1 rate. `_increaseBalance` does `totalAssets += assets` before `convertToShares`. Alice's 32 ETH is priced against 64 ETH of assets and 32 shares, so she is minted 16 shares. Those shares are worth 21.333 ETH. The original 32 shares redeem for 42.666 ETH. After parking the 32 ETH principal, the shareholder's profit is 10.666 ETH, which is Alice's loss aside from 1 wei of rounding left in the vault.

## The vulnerable code

```solidity
if (assets + totalAssets > maxDeposit(_of)) revert DepositMoreThanMax();
totalAssets += assets; // @> VULN
uint256 shares = convertToShares(assets);
_mint(_of, shares);
ownerToNode[_of] += assets;
```

`increaseBalanceFixed` mints the shares first, then adds the assets. Alice receives 32 shares. The original holder redeems exactly 32 ETH, and Alice's remaining shares are worth 32 ETH.

## Root cause

`convertToShares` is `assets * supply / totalAssets`. Including the deposit in `totalAssets` before the division charges the depositor the post-deposit price, so part of their assets is donated to existing shareholders.

## Preconditions

- The vault is already open at a 1:1 rate (the report's 32 ETH / 32e18 shares).
- `maxDeposit` is above the post-deposit total (1000 ETH here), so the guard does not revert.
- An existing shareholder can redeem after the mispriced mint.

## Attack walkthrough

1. Bootstrap 32 ETH and 32 shares to the existing shareholder.
2. Alice calls `increaseBalance` with 32 ETH.
3. `totalAssets` becomes 64 before the share calculation. Shares minted = `32 * 32 / 64 = 16`.
4. Supply is 48. Alice's 16 shares preview to `16 * 64 / 48 = 21.333 ETH`.
5. The shareholder redeems 32 shares for `32 * 64 / 48 = 42.666 ETH` and returns 32 ETH of principal. Profit is 10.666 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Vault is 32 ETH and 32 shares"] --> B["Alice sends 32 ETH"]
    B --> C["totalAssets becomes 64 before shares are priced"]
    C --> D["Alice is minted 16 shares worth 21.333 ETH"]
    D --> E["Existing shareholder redeems 10.666 ETH above principal"]
```

## Impact

The depositor loses 10.666 ETH of the 32 ETH they just added. That value accrues to whoever already held shares. The report's arithmetic is the same: 32 ETH of new assets produces 16e18 shares worth 21.33 ETH.

## Fix

**Price and mint the shares before adding the deposit to totalAssets.** `_increaseBalance` now
calls `convertToShares` and `_mint` while `totalAssets` still holds the pre-deposit value, and
only then does `totalAssets += assets`. This is the order Karak shipped
([NativeVault `_increaseBalance` in the Code4rena contest codebase](https://github.com/code-423n4/2024-07-karak/blob/53eb78ebda718d752023db4faff4ab1567327db4/src/NativeVault.sol#L497-L505)).
Storage layout and the external interface are unchanged.

```diff
     function _increaseBalance(address _of, uint256 assets) internal {
         if (assets + totalAssets > maxDeposit(_of)) revert DepositMoreThanMax();
-        totalAssets += assets; // @> VULN: shares are priced against assets that already include this deposit
-        // FIX: uint256 shares = convertToShares(assets); _mint(_of, shares); totalAssets += assets;
+        // FIX: price the shares against the pre-deposit totalAssets, then count the deposit
         uint256 shares = convertToShares(assets);
         _mint(_of, shares);
+        totalAssets += assets; // FIX: moved below the mint (Karak's shipped order)
         ownerToNode[_of] += assets;
     }
 
     /// @notice Recommended order. Not used by run().
     function increaseBalanceFixed(address _of, uint256 assets) external {
         require(asset.transferFrom(msg.sender, address(this), assets), "pull");
-        if (assets + totalAssets > maxDeposit(_of)) revert DepositMoreThanMax();
-        uint256 shares = convertToShares(assets);
-        _mint(_of, shares);
-        totalAssets += assets;
-        ownerToNode[_of] += assets;
+        _increaseBalance(_of, assets); // same order now; via-IR would otherwise merge the two bodies
     }
```

**Why it stops the exploit.** The attack depends on Alice's 32 ETH being priced against 64 ETH
of assets. With the fix, `convertToShares` divides by the 32 ETH already in the vault, so she is
minted `32 * 32 / 32 = 32` shares; supply and assets both become 64 and the rate stays 1:1. The
run's check that she holds only 16 shares fails with `alice got 16 shares`, and the whole run is
rolled back: the shareholder gains 0 ETH. Made on its own, the same deposit gives Alice 32
shares worth 32 ETH, and the existing shareholder redeems exactly its 32 ETH.

**Provenance.** Pashov's recommendation for H-04 is this reorder, and Karak's later codebase
(the July 2024 Code4rena contest, after the Pashov fixes review at karak-restaking commit
`0d59567`) has the same order. One extra change in the PoC file: its helper
`increaseBalanceFixed` (not called by the attack) now calls the fixed `_increaseBalance`
instead of repeating the same lines. Behaviour is identical; without it the via-IR optimizer
merges the two now-identical bodies and the Playground would show the patched deposit on
`increaseBalanceFixed`'s lines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho.sol](patch/src/test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho.sol);
[test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho_patch.sol](test/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_alice_minted_half_the_shares` (control, original code) | PASS: Alice gets 16 shares, the shareholder keeps 10.666 ETH of profit |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `alice got 16 shares`; profit 0, Alice keeps her 32 ETH; a standalone deposit mints 32 shares and the shareholder redeems exactly 32 ETH |
| `test_patched_depositsMintAtPreDepositPrice` (functionality) | PASS: empty vault mints 1:1; at 2 ETH/share, 20 ETH mints 10 shares and 4 ETH via `increaseBalanceFixed` mints 2; `maxDeposit` still reverts above 1000 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on `convertToShares`, which now runs
before the deposit is counted.

## How to reproduce

```bash
cd 38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38492-h-04-increasebalance-mints-fewer-shares-than-expected-pasho.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Karak-security-review-June.md
- Blamed line: `NativeVault._increaseBalance` `totalAssets += assets` before `convertToShares`
