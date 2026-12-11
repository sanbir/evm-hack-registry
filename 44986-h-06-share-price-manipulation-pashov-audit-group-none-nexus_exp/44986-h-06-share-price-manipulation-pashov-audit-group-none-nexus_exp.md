# Nexus: a 100 wei donation sets the share price to 0 and traps a 100 stETH deposit

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 stETH plus 100 wei stuck in the strategy, with 0 shares minted |
| **Vulnerable contract** | `DepositETH._updateSharePrice` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Share price uses `nETHMinted` while it is still 0 |

## TL;DR

`getRewards` treats any stETH above the accounted strategy balance as a reward. A direct transfer of 100 wei does that while `nETHMinted` is 0. `_updateSharePrice` stores `0 * BASE_POINT / 100`, so the price is 0. The next depositor pays 100 stETH and receives 0 shares. Withdraw reverts. The 100 stETH stays in the strategy. The control keeps the price at `BASE_POINT` when no shares exist, and the depositor withdraws.

## Background

Pashov Audit Group's Nexus review of 2024-11-29, finding H-06. The same shape is described for the ETH vault's `LidoStrategy.getRewards` and for the USD vault's DSR strategy. The recommended mitigation is to mint an initial share amount so the price cannot be zeroed by the first donation.

## The vulnerable code

```solidity
function getRewards(address receiver, StrategyStruct memory _strategyBalance) public view returns (uint256) {
    uint256 balance_strategy = _strategyBalance.valueDeposited + _strategyBalance.rewardsEarned - _strategyBalance.valueWithdrawn;
    if (IERC20Like(TOKEN_ADDRESS).balanceOf(receiver) > balance_strategy) {
        return IERC20Like(TOKEN_ADDRESS).balanceOf(receiver) - balance_strategy;
    } else {
        return 0;
    }
}

// @> VULN: nETHMinted is 0, so sharePrice becomes 0 and the next deposit mints no shares
sharePrice = (nETHMinted) * BASE_POINT / (ethDeposited - ethWithdrawn + rewardsClaimed);
```

The deposit then does:

```solidity
uint256 nETHShares = (sharePrice * _value) / BASE_POINT;
```

## Root cause

The price is `shares * BASE / assets` with no virtual offset. A reward that arrives before the first share mint makes the numerator 0 and the denominator positive. Every later deposit mints 0 shares and still transfers the assets in.

## Preconditions

- The vault is new: `nETHMinted` is 0 and `ethDeposited` is 0.
- Anyone can transfer stETH to the strategy. That transfer is not a deposit.
- A later user calls `deposit`.

## Attack walkthrough

1. The attacker transfers 100 wei of stETH to the strategy.
2. `updateRewards` sees a 100 wei surplus and calls `_updateSharePrice`.
3. `sharePrice` is stored as 0.
4. The victim deposits 100 stETH. The share mint is 0. The tokens move to the strategy.
5. `withdraw` reverts because the victim has no shares.
6. The strategy balance is 100 stETH plus 100 wei.

## Diagrams

```mermaid
flowchart TD
    A["100 wei is donated to the strategy"] --> B["getRewards returns 100 wei"]
    B --> C["VULN stores sharePrice 0 because nETHMinted is 0"]
    C --> D["Victim deposits 100 stETH"]
    D --> E["Shares minted are 0"]
    E --> F["Withdraw reverts"]
    F --> G["100 stETH plus 100 wei stays in the strategy"]
    B --> H["Control keeps the price at BASE_POINT"]
    H --> I["Victim withdraws the deposit"]
```

## Impact

The depositor paid 100 stETH and cannot withdraw it. Together with the 100 wei donation, the strategy holds 100.000000000000000100 stETH and no shares exist to claim it. The control returns the deposit to the victim and leaves the strategy empty.

## Remediation

If `nETHMinted` is 0, keep `sharePrice` at `BASE_POINT`, or mint a virtual starting supply before rewards can be accounted. Do not divide a zero share supply by a positive balance.

## Fix

**Keep the share price at BASE_POINT until the first shares are minted.** `_updateSharePrice`
already fell back to `BASE_POINT` when the vault held no assets. The patch also takes that branch
while `nETHMinted` is 0, so the division `nETHMinted * BASE_POINT / totalEthBalance` only runs once
shares exist. Storage layout and the external interface are unchanged.

```diff
     function _updateSharePrice(uint256 _rewardsEarned) internal {
         rewardsClaimed += _rewardsEarned;
         uint256 totalEthBalance = (ethDeposited - ethWithdrawn + rewardsClaimed);
-        if (totalEthBalance == 0) {
+        if (totalEthBalance == 0 || nETHMinted == 0) { // FIX: no shares yet -> keep the 1:1 price
             sharePrice = BASE_POINT;
         } else {
-            // @> VULN: nETHMinted is 0, so sharePrice becomes 0 and the next deposit mints no shares
+            // nETHMinted > 0 here, so a donation can only raise the assets per share, never zero the price
             sharePrice = (nETHMinted) * BASE_POINT / (ethDeposited - ethWithdrawn + rewardsClaimed);
         }
         emit SharePriceUpdated(sharePrice);
```

**Why it stops the exploit.** The attack needs `updateRewards` to store a price of 0 while no
shares exist. The 100 wei donation is still booked (`rewardsClaimed` is 100), but with
`nETHMinted` at 0 the price stays `1e18`. The victim's 100 stETH deposit mints 100e18 shares, and
the full 100 stETH plus the 100 wei donation can be withdrawn. The exploit's own check
`require(price == 0)` fails, so `run()` reverts with `price`.

**Provenance.** Derived. Pashov's
[H-06](https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md)
recommends that the admin mint an initial amount of shares at deployment. The report names a
fixes-review commit (`df7a1d6`) in `Nexus-2023/NativeYield`, but that repository is not public,
so the change Nexus shipped could not be checked. In this PoC the exploit deploys the vault itself
and there is no admin seeding step, so the patch removes the zero-supply division in code instead,
the first option in the Remediation above and the same guard as the PoC's control contract
`DepositETHFixed`. A seed mint at deployment, as the report recommends, also makes it expensive to
round a very small share supply's price down to 0 with a later, larger donation; the guard alone
covers the empty-vault case this finding describes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus.sol](patch/src/test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus.sol);
[test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus_patch.sol](test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_share_price_locks_100_steth` (control, original code) | PASS: price 0, victim 0 shares, withdraw blocked, 100 stETH + 100 wei stuck |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `price`; replayed step by step, the price stays 1e18, the victim gets 100e18 shares and withdraws 100 stETH + 100 wei, the strategy is left empty |
| `test_patched_depositRewardWithdrawStillWork` (vault still works) | PASS: 1:1 first deposit, a 10 stETH reward lowers the price to 100/110, a second depositor gets ~100e18 shares for 110 stETH, both withdraw 110 stETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `nETHMinted == 0` check that
keeps the price at `1e18`.

## How to reproduce

```bash
cd 44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus_exp
forge test -vv
```

`test_exploit_zero_share_price_locks_100_steth` asserts price 0, zero shares, a blocked withdraw, and the stuck balance. `test_control_keeps_share_price_when_no_shares_exist` asserts the victim receives at least 100 stETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md
