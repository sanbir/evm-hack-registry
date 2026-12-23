# Harmonix FundContract — first depositor inflates the share price and takes the next deposit

> **Vulnerability classes:** vuln/arithmetic/rounding · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Harmonix Finance (Hyperliquid vault) |
| **Finding** | Shieldify C-01, AuditVault 57883 |
| **Vulnerable code** | `FundContract._updateNav` |
| **Harm** | Second depositor's share balance is 0; attacker profit is that depositor's 100 assets |
| **Chain** | local synthetic |

## TL;DR

Share price is `nav * 10**decimals / totalSupply`, with no virtual offset. The attacker deposits 2 wei, withdraws 1 share, and donates 1,000 assets straight into the balance contract. Supply is 1 share. NAV is about 1,000. The next depositor sends 100 assets and receives 0 shares. The attacker redeems the remaining share and is paid the donation back plus the 100. Net profit is 100. The victim's share balance stays 0.

The control adds a virtual offset of 1,000 shares in the conversion. The same second deposit mints 299 shares instead of 0.

## The vulnerable code

```solidity
uint256 nav = getFundNavValue() +
    asset.balanceOf(balanceContract) +
    withdrawPoolAmount -
    excludedTradingFee;
// @> VULN: price is nav / supply with no virtual offset.
uint256 newPricePerShare = (nav * 10 ** decimals()) / totalSupply();
```

A direct transfer to `balanceContract` increases `nav` and does not mint shares. The warden's mitigation is to mint `10**3` dead shares (a virtual offset) so this division cannot be pushed to zero for a normal deposit.

## Root cause

`deposit` on an empty vault mints one share per wei of assets. After that, price is a plain ratio of the balance-contract balance to `totalSupply`. Donating assets is not a deposit, so the ratio moves without a matching share mint. The next depositor's share amount rounds down to 0, and the existing shareholder owns 100% of the new balance.

## Preconditions

The vault supply can be 1 wei of shares. The asset is a normal ERC-20 the attacker can transfer directly to the balance contract. No admin, no oracle, and no time delay. The victim's deposit is smaller than the inflated price of one share.

## Attack walkthrough

1. Attacker deposits 2 wei. The empty vault mints 2 shares and prices them one-to-one.
2. Attacker withdraws 1 share. 1 share and 1 wei remain. `_updateNav` computes price as nav / supply.
3. Attacker transfers 1,000 assets to the balance contract. Supply stays 1. NAV becomes 1,000e18 + 1.
4. The second depositor deposits 100 assets. Shares round to `100e18 / (1000e18 + 1 + 100e18) = 0`.
5. `sharesOf` for the victim is 0. The 100 assets are in the balance contract.
6. Attacker withdraws the last share and receives 1,100e18 + 1. Against a starting balance that included the 1,000 donation, the profit is exactly 100.

The control uses `shares = assets * (supply + 1000) / (assetsBefore + 1)`. The same 2 wei mint 2,000 shares. After the same 1,000 donation, the 100-asset deposit mints 299 shares.

## Diagrams

```mermaid
flowchart TD
    A["Attacker deposits 2 wei and receives 2 shares"] --> B["Withdraws 1 share and leaves 1 wei"]
    B --> C["Donates 1000 assets into the balance contract"]
    C --> D["VULN: price equals nav divided by 1 share"]
    D --> E["Second depositor sends 100 assets"]
    E --> F["Share mint rounds to 0"]
    F --> G["Attacker redeems 1 share and profits 100"]
```

## Impact

The second depositor loses the full 100 assets. Their share balance is 0, so they cannot redeem. The attacker is repaid the donation and keeps the 100 as profit. A larger donation raises the minimum deposit that still mints one share, so later users either mint 0 and lose everything, or lose the rounding remainder.

## Fix

**Lock 1,000 dead shares at address(0) on the first deposit.** On an empty vault, `deposit()`
now takes `MINIMUM_SHARES = 10**3` shares out of the first deposit and mints them to `address(0)`,
and the first deposit must be larger than that. A later deposit is priced against the balance
before the transfer, so it mints shares it can redeem in full. The storage layout and the
external interface are unchanged; `MINIMUM_SHARES` is an internal constant.

```diff
     mapping(address => uint256) public balanceOf;
+    uint256 internal constant MINIMUM_SHARES = 10 ** 3; // FIX: dead shares locked by the first deposit
```

```diff
     function deposit(uint256 _amount, address _receiver) public returns (uint256 shares) {
-        asset.transferFrom(msg.sender, balanceContract, _amount);
         if (_totalSupply == 0) {
-            shares = _amount;
+            asset.transferFrom(msg.sender, balanceContract, _amount);
+            require(_amount > MINIMUM_SHARES, "first deposit too small"); // FIX
+            shares = _amount - MINIMUM_SHARES;
+            _totalSupply = MINIMUM_SHARES; // FIX: 10**3 shares minted to address(0), never redeemable
+            balanceOf[address(0)] = MINIMUM_SHARES;
             pricePerShare = 10 ** decimals();
         } else {
-            _updateNav();
-            shares = (_amount * 10 ** decimals()) / pricePerShare;
+            // FIX: price against the balance before these assets arrive, or the deposit mints against itself.
+            uint256 navBefore = getFundNavValue() +
+                asset.balanceOf(balanceContract) +
+                withdrawPoolAmount -
+                excludedTradingFee;
+            shares = (_amount * _totalSupply) / navBefore;
+            asset.transferFrom(msg.sender, balanceContract, _amount);
         }
         _totalSupply += shares;
         balanceOf[_receiver] += shares;
```

**Why it stops the exploit.** The attack needs the whole supply to shrink to 1 share before the
donation, so that `nav / totalSupply()` prices that share at about 1,000 USD. With the fix the
1,000 dead shares can never be redeemed, so the supply never drops below 1,000. The PoC's 2-wei
first deposit cannot even cover the dead shares: `run()` reverts with `first deposit too small`,
no shares are minted, and the second depositor keeps its 100 USD. Run with a first deposit that
does pass the check (1,001 wei, 1 attacker share), the same 1,000 USD donation gives the victim
100 shares instead of 0, and the attacker ends 999.00 USD down. With no donation, the next 100 USD
deposit mints and redeems 100 USD, and the attacker's 1 share withdraws at most 1 wei.

**Provenance.** Shieldify recommended minting 10\*\*3 shares to the zero address after deployment,
and Harmonix marked C-01 Fixed (fix-review commit `9fd411c` in the
[report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md)).
The `harmonixfi/core-contracts` repository is not public, so the shipped code could not be
checked. The patch implements the recommendation inside `deposit()`, in the style of Uniswap V2's
`MINIMUM_LIQUIDITY`: the first deposit pays for the dead shares, because in this PoC the attacker
deploys the fund and there is no separate deployer seed deposit. This is a dead-share mint, not
the virtual offset that the PoC's control contract `FundOffset` uses; both stop the attack.
Pricing a later deposit against the balance before the transfer is our addition, not part of
Shieldify's recommendation. The original `deposit()` prices a deposit against a balance that
already includes it, which shortchanges each later depositor once the dead shares exist. Because
the non-empty branch no longer calls `_updateNav()`, the public `pricePerShare` is now refreshed
only by the first deposit and by `withdraw()`; `withdraw()` still calls `_updateNav()` before
paying out, so redemptions are unaffected.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds.sol](patch/src/test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds.sol);
[test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds_patch.sol](test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_depositor_gets_zero_shares` (control, original code) | PASS: second depositor has 0 shares, attacker profit 100 USD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `first deposit too small`; the second depositor keeps 100 USD, attacker profit 0, no shares minted |
| `test_patched_donationAttackUnprofitable` | PASS: with a 1,001-wei first deposit and the same 1,000 USD donation, the second depositor gets 100 shares and the attacker loses 999.00 USD |
| `test_patched_firstDepositorCanDepositAndWithdraw` | PASS: a 10 USD first deposit redeems at 1:1; a later 10e18 deposit into the 1,000-wei dead-share vault mints and redeems 10e18 |
| `test_patched_smallFirstDepositDoesNotStealTheNext` | PASS: deposit(1001) then 100e18 with no donation; the next depositor redeems 100e18 and the attacker withdraws at most 1 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `FundContract`. "Go to the fix" stops on the new check in
`deposit()`, where the attacker's 2-wei first deposit reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds.md
- Report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md
- Reviewed tree: https://github.com/harmonixfi/core-contracts/tree/f02157aba919dcdd4a1133669361224108c5caef (`contracts/vaults/hyperliquid/fundContract.sol`, `_updateNav`)
