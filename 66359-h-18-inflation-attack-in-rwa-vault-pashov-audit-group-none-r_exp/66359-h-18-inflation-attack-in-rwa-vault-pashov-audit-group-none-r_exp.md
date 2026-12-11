# Regnum Aurum: a 1-wei deposit plus a donation lets one share redeem a later 1000 ether deposit

> **Vulnerability classes:** `vuln/arithmetic/precision-loss` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Victim deposits 1000 ether and receives 0 shares. The attacker redeems that 1000 ether with 1 share |
| **Vulnerable contract** | `RWAVault.depositAsset` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, optimizer 200 |
| **Bug class** | First-depositor share price uses the raw adapter balance |

## TL;DR

`totalValue()` is the adapter's token balance. The first depositor mints 1 share for 1 wei. A direct 1000 ether transfer into the adapter does not mint shares, so the price of that one share becomes about 1000 ether. The victim's later 1000 ether deposit computes `deposited * supply / totalAssets` and floors to 0 shares. Redeeming the 1 share returns the victim's 1000 ether.

## Background

Pashov Audit Group's May 2025 Regnum Aurum review, finding H-18. The report's share mint is 1:1 on an empty vault and `deposited * supply / assets` afterwards. `totalAssets()` sums `totalValue()`, and `totalValue()` returns `token.balanceOf(adapter)`. Donating tokens into an adapter raises the price without minting shares.

## The vulnerable code

```solidity
sharesMinted = (depositedAssetValue * supplyBefore) / assetsBefore; // @> VULN: donation inflates assetsBefore, so this floors to 0
```

`assetsBefore` is `totalAssets()`, which reads the adapter balance. There is no virtual offset. The report's recommended direction for the related swap is to take `minDy` from the caller. The share-price side of the same donation is what this run shows: the victim must not be given 0 shares for a non-zero deposit.

```diff
- sharesMinted = (depositedAssetValue * supplyBefore) / assetsBefore;
+ sharesMinted = (depositedAssetValue * (supplyBefore + 1)) / (assetsBefore + 1);
```

## Root cause

The exchange rate trusts a balance that anyone can increase with `transfer`. The numerator is the new deposit and the denominator is the donated balance, with only 1 share of supply. Integer division rounds the victim to 0.

## Preconditions

- The vault has no virtual shares or assets.
- The attacker is the first depositor and can transfer tokens into the adapter.
- The victim deposits after that transfer, in the same transaction here.

## Attack walkthrough

1. Attacker deposits 1 wei and receives 1 share.
2. Attacker transfers 1000 ether to the adapter. Supply stays 1.
3. Victim deposits 1000 ether. Shares minted are 0.
4. Attacker redeems 1 share and moves the victim's 1000 ether out.

## Diagrams

```mermaid
flowchart TD
    A["First deposit mints 1 share for 1 wei"] --> B["1000 ether is transferred into the adapter"]
    B --> C["Victim deposits 1000 ether"]
    C --> D["VULN: deposited times supply over assets floors to 0"]
    D --> E["The 1 share redeems the adapter balance"]
    E --> F["1000 ether of the victim deposit is extracted"]
```

## Impact

The victim's token balance is 0 and their share balance is 0. The extracted-deposit contract holds 1000 ether that the victim paid. The attacker's own donation is returned inside the same redemption; the 1000 ether profit is the victim's deposit.

## Remediation

Mint shares with a virtual offset, or reject a deposit that would mint 0 shares. Do not let `totalAssets()` increase on a bare token transfer.

## Fix

**Price vault shares with virtual shares and a virtual asset.** `depositAsset` and `redeem`
compute shares against `supply + VIRTUAL_SHARES` (1e3) and `totalAssets() + 1`, the way
OpenZeppelin's ERC-4626 defends against inflation attacks, and the empty-vault 1:1 branch is
removed. Apart from one new constant (with its public getter), the storage layout, the
adapter and the existing functions' signatures are unchanged.

```diff
     uint256 public supply;
+    uint256 public constant VIRTUAL_SHARES = 1e3; // FIX: virtual shares (decimals offset 3) for the share math
 
@@
         uint256 depositedAssetValue = adapter.deposit(amount, msg.sender);
-        if (supplyBefore == 0 || assetsBefore == 0) {
-            sharesMinted = depositedAssetValue;
-        } else {
-            sharesMinted = (depositedAssetValue * supplyBefore) / assetsBefore; // @> VULN: donation inflates assetsBefore, so this floors to 0
-        }
+        // FIX: no 1:1 branch for an empty vault; the offset below prices every deposit, the first one too.
+        // FIX: virtual shares and one virtual asset, so a donation cannot round the next mint to 0.
+        sharesMinted = (depositedAssetValue * (supplyBefore + VIRTUAL_SHARES)) / (assetsBefore + 1);
+        // A donation is now shared with the VIRTUAL_SHARES, so the donor loses most of it.
         shares[receiver] += sharesMinted;
         supply += sharesMinted;
     }
 
     function redeem(uint256 shareAmount, address receiver) external returns (uint256 assets) {
-        assets = (shareAmount * totalAssets()) / supply; // S6
+        assets = (shareAmount * (totalAssets() + 1)) / (supply + VIRTUAL_SHARES); // S6 FIX: same offset on redeem
```

**Why it stops the exploit.** The attack needs one share to own the whole vault, so that a
donation prices the next deposit at 0 shares. With the fix the 1 wei first deposit mints
1 * 1000 / 1 = 1000 shares, and after the 1000 ether donation the victim's 1000 ether deposit
mints 1000 ether * 2000 / (1000 ether + 2) = 1999 shares, not 0. `run()` requires the victim to
hold 0 shares, so it reverts with `victim shares` and nothing is extracted. Played to the end
against the patched vault, the same sequence costs the attacker 499.87 ether of the donation
(it is shared with the virtual shares) and the victim redeems 999.75 of its 1000 ether.

**Provenance.** Derived. Pashov's H-18 recommendation (take `minDy` as an input in the
liquidation swap) covers the liquidation side of the donation; this PoC models the share-price
side, which that recommendation does not change. The May 2025 report is no longer published in
`pashov/audits` and Regnum Aurum's contracts repository is not public, so the shipped fix could
not be checked. The patch applies this write-up's Remediation (a virtual offset) on both
conversions, as OpenZeppelin does. The sample diff in "The vulnerable code" (`supply + 1` over
`assets + 1` in the mint only) is not enough on its own: a 2000 ether donation would still
round the victim's 1000 ether deposit to 0 shares.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.sol](patch/src/test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.sol);
[test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r_patch.sol](test/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_victim_receives_zero_shares_and_loses_1000_ether` (control, original code) | PASS: victim holds 0 shares, 1000 ether extracted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim shares`; 0 extracted, adapter empty, no shares booked |
| `test_patched_donationNoLongerSteals` (whole sequence, patched code) | PASS: attacker 1000 shares, victim 1999; attacker loses 499.87 ether, victim redeems 999.75 ether |
| `test_patched_depositRedeemRoundTrip` (honest users) | PASS: two deposits at the same price, both redeem their deposit back (within 1 wei) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the victim's mint, which now gives
1999 shares.

## How to reproduce

```bash
cd 66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r_exp
forge test -vv
```

`test_victim_receives_zero_shares_and_loses_1000_ether` asserts 0 victim shares and 1000 ether extracted. `test_control_donation_is_what_zeros_the_share` shows the same division without the donation mints 1000 ether of shares.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66359-h-18-inflation-attack-in-rwa-vault-pashov-audit-group-none-r.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Reduced from the `depositAsset` / `totalAssets` / `totalValue` quotes in that report
