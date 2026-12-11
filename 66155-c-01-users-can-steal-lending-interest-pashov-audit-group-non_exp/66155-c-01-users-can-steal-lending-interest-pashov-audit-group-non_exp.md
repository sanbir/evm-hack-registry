# RAAC: moving raw RToken onto an older index withdraws 100 crvUSD of unearned interest

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 crvUSD of interest that was not accrued on the transferred principal. The attacker withdraws 400 instead of the fair 300 |
| **Vulnerable contract** | `RToken._update` |
| **Attacker EOA** | `0x000000000000000000000000000000000001026b` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Transfer moves raw balance and leaves both liquidity indexes stale |

## TL;DR

`balanceOf` prices an account as raw principal plus `raw * (liquidityIndex - user.index) / RAY`. `transfer` moves the raw units and never writes either index. 100 raw units opened at the current index are moved onto an account whose index is one ray older. Those units are then priced as if they had been deposited at the old index. The attacker withdraws 400 crvUSD. The fair claim of both accounts was 300. The control accrues both indexes before the move and pays 300.

## Background

Pashov Audit Group's 6 May 2025 review of Regnum Aurum, finding C-01. Lenders of crvUSD receive RToken. The report says a transfer from a higher `_userState[account].index` to a lower one earns more interest than the position accrued, because pending interest is not processed and the index is not updated.

## The vulnerable code

```solidity
if (from != address(0)) {
    ILendingPool(_lendingPool).updateUserReward(from);
}
if (to != address(0) && to != from) {
    ILendingPool(_lendingPool).updateUserReward(to);
}
// @> VULN: raw RToken moves without accruing interest or writing either account's index
super._update(from, to, amount);
```

`updateUserReward` does not change `_userState[account].index`. The raw balance that arrives is still priced with the recipient's old index:

```solidity
uint256 userIndex = liquidityIndex - _userState[account].index;
if (userIndex == 0) return rawBalance;
return rawBalance + rawBalance.rayMul(userIndex);
```

## Root cause

Interest is a function of the recipient's stored index, and the transfer path never sets that index to the current liquidity index or mints the interest already owed into raw balance. Fresh principal inherits the recipient's entire historical gap.

## Preconditions

- Liquidity index is 2e27.
- The attacker holds 100 raw RToken recorded at index 1e27. That position is worth 200 crvUSD.
- A second account holds 100 raw RToken recorded at index 2e27. That position is worth 100 crvUSD.
- The RToken contract holds 400 crvUSD, which is the 200 of deposits plus a 200 interest reserve.

## Attack walkthrough

1. Before the transfer the two claims sum to 300 crvUSD.
2. 100 raw units move from the fresh account to the old account. The reward hook runs and the indexes stay put.
3. The old account now has 200 raw units and index 1e27, so `balanceOf` returns 400.
4. `withdraw` pays that 400 crvUSD out of the pool.
5. The excess over the fair 300 is 100 crvUSD.
6. The control accrues both accounts up to index 2e27 before the transfer, so the same move withdraws 300 and leaves 100 in reserve.

## Diagrams

```mermaid
flowchart TD
    A["Old account: 100 raw at index 1e27, worth 200"] --> B["Fresh account: 100 raw at index 2e27, worth 100"]
    B --> C["transfer moves 100 raw and does not write either index"]
    C --> D["VULN: recipient index stays 1e27"]
    D --> E["200 raw is priced as 400 crvUSD"]
    E --> F["withdraw pays 400 and the fair claim was 300"]
    C --> G["Control accrues both indexes to 2e27 first"]
    G --> H["Control withdraws 300 and leaves 100 in reserve"]
```

## Impact

The attacker receives 400 crvUSD. The two positions were only owed 300. The extra 100 crvUSD is interest the transferred principal never accrued, taken from the pool reserve. Other lenders' interest reserve is smaller by that 100. The control pays the fair 300.

## Remediation

On transfer, accrue both accounts: mint the pending interest into raw balance and set both indexes to the current liquidity index before moving raw units. That is the fix the report recommends.

## Fix

**Mint both accounts' pending interest and sync their index before moving raw RToken.**
`RToken._update` now reads the current liquidity index and calls a new internal
`_mintUserInterest` for the sender and the recipient before `super._update` moves raw units:
each account's accrued interest is minted into its raw balance and its stored index is set to
the current liquidity index. Storage layout and the external interface are unchanged; the no-op
`updateUserReward` hooks stay. This is the mechanism RAAC shipped in its later `RToken`
([`_update` / `_mintUserInterest`](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/97587ed3688ff62ab67e292719bbd4a33140b264/contracts/core/tokens/RToken.sol)).

```diff
             ILendingPool(_lendingPool).updateUserReward(to);
         }
-        // actual share amount is
-        // @> VULN: raw RToken moves without accruing interest or writing either account's index
+        // FIX: mint each account's pending interest into its raw balance and set its index to now
+        uint256 currentLiquidityIndex = ILendingPool(_lendingPool).getNormalizedIncome();
+        if (from != address(0)) _mintUserInterest(from, currentLiquidityIndex);
+        if (to != address(0)) _mintUserInterest(to, currentLiquidityIndex);
         super._update(from, to, amount);
     }
 
     function withdraw(address account) external returns (uint256 paid) {
         paid = balanceOf(account);
         uint256 raw = super.balanceOf(account);
         require(usd.transfer(account, paid), "pay");
         if (raw > 0) super._update(account, address(0), raw);
     }
+
+    function _mintUserInterest(address user, uint256 currentPoolIndex) internal {
+        uint256 userBalance = super.balanceOf(user);
+        // If user has no balance, just update index
+        if (userBalance == 0) {
+            _userState[user].index = currentPoolIndex;
+            return;
+        }
+        uint256 userIndex = currentPoolIndex - _userState[user].index;
+        // Update user index to the current liquidity index to prevent interest exploitation
+        _userState[user].index = currentPoolIndex;
+        // Mint the accrued interest into the raw balance
+        if (userIndex > 0) _mint(user, userBalance.rayMul(userIndex));
+    }
```

**Why it stops the exploit.** The attack needs the 100 fresh raw units to land on an account
whose index is still 1e27. With the fix, the recipient is accrued first: its 100 raw units earn
their 100 of interest as raw balance and its index becomes 2e27, so the arriving 100 units are
priced from 2e27 and earn nothing. After the transfer the account holds 300 raw at the current
index and `balanceOf` returns 300, the fair claim, not 400. `withdraw` pays 300, and the PoC's
`require(inflated == 400 ether)` reverts with `inflated`, rolling the run back: the RToken
contract keeps its 400 crvUSD.

**Provenance.** Pashov's recommendation is to accrue the pending interest of both accounts and
update their index on transfer. RAAC's later `RToken` (the Guardian bounty snapshot of
gundam-foundation/contracts at c864e49) does that in `_update` through `_mintUserInterest`, and
the patch ports that function. The PoC's model prices a position as
`raw + raw * (index - userIndex) / RAY` rather than RAAC's `raw * index / userIndex`, so the
ported function mints `raw.rayMul(index - userIndex)`. The PoC's own `RTokenFixed` (used by the
control test) applies the same idea and is left unchanged in the patched copy.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non.sol](patch/src/test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non.sol);
[test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non_patch.sol](test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transfer_steals_100_crvusd_interest` (control, original code) | PASS: fair claim 300, inflated claim 400, attacker withdraws 400 crvUSD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated`; the RToken contract keeps 400 crvUSD, attacker gets 0 |
| `test_patched_transferPreservesFairClaims` (same transfer, step by step) | PASS: claim stays 300 (300 raw at index 2e27), `withdraw` pays 300, 100 of reserve remains |
| `test_patched_depositAccrueTransferWithdraw` (honest flow) | PASS: two lenders accrue, transfer 50 at index 1.5e27, keep accruing to 2e27 and withdraw 150 and 300, exactly what the pool held |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed RToken. "Go to the fix" stops where the recipient's 100 of pending
interest is minted into its raw balance, before the transferred units arrive.

## How to reproduce

```bash
cd 66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non_exp
forge test -vv
```

`test_exploit_transfer_steals_100_crvusd_interest` asserts a fair claim of 300, an inflated claim of 400, and an attacker balance of 400. `test_control_accrue_on_transfer_pays_300` asserts the accrued transfer pays 300 and leaves 100 in the token contract. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
