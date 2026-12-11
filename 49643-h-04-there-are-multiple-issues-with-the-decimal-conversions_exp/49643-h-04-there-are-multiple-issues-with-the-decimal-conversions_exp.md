# BakerFi: redeem pays 1e18 raw USDC for one 18-decimal share

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 share that is worth 1 USDC withdraws 1e12 USDC |
| **Vulnerable contract** | `StrategyLeverage._undeploy` |
| **Attacker EOA** | `0x0000000000000000000000000000000000049643` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | 18-decimal `withdrawAmount` is spent as 6-decimal raw units |

## TL;DR

`StrategyLeverage` keeps `totalAssets` in 18 decimals. `_redeemInternal` computes `withdrawAmount = shares * totalAssets / totalSupply` in that scale and passes it to `_undeploy`. `_undeploy` transfers that integer as raw USDC. USDC has 6 decimals, so one internal token, which is `1e18` in the vault's units and `1e6` raw, is paid as `1e18` raw. That is `1e12` times the fair amount. The strategy still holds `999 ether` of raw units afterward, which is the other depositors' USDC minus the extra that was taken.

## Background

Code4rena's December 2024 BakerFi invitational, finding H-04 by 0xlemon. The report lists several decimal mismatches. This reproduction is the redeem path: `totalAssets()` is documented as 18-decimal, `withdrawAmount` is derived from it, and the AAVE and Morpho `_withdraw` helpers are supposed to scale that amount down to the token's decimals before pulling. They do not. The team mitigated the set in baker-fi/bakerfi-contracts pull 24.

## The vulnerable code

```solidity
uint256 withdrawAmount = (shares * totalAssets) / (totalSupply + shares);
if (withdrawAmount == 0) revert NoAssetsToWithdraw();
totalAssets -= withdrawAmount;
retAmount = _undeploy(withdrawAmount);

function _undeploy(uint256 amount) internal returns (uint256) {
    // @> VULN: withdrawAmount is 18-decimal and _undeploy spends it as raw USDC (6 decimals)
    require(usdc.transfer(msg.sender, amount), "pull");
    return amount;
}
```

The vault is seeded with `totalAssets = 1000 ether` and `totalSupply = 1000 ether`. Redeeming `1 ether` of shares produces `withdrawAmount = 1 ether`. Fair raw USDC is `1 ether / 1e12 = 1e6`.

## Root cause

The strategy's internal accounting is 18 decimals for every asset, including 6-decimal USDC. The undeploy path treats the internal amount as the token's raw amount. Scaling by `10**(18 - decimals)` is missing on the way out.

## Preconditions

- The underlying token has 6 decimals.
- The strategy holds at least `1e18` raw units, here `1000 ether` of raw USDC, so the oversized transfer succeeds.
- The caller owns `1 ether` of the 18-decimal shares.

## Attack walkthrough

1. `run` records the fair raw amount, `1e6`.
2. `redeem(1 ether)` burns one share. `withdrawAmount` is `1 ether`.
3. `totalAssets` drops by that 18-decimal amount. The books move by one token.
4. `_undeploy` transfers `1e18` raw units to the caller.
5. The caller's USDC balance is `1 ether`. The strategy has `999 ether` of raw units left.
6. The control divides by `1e12` and transfers `1e6`.

## Diagrams

```mermaid
flowchart TD
    A["1000 shares and totalAssets of 1000 ether"] --> B["redeem burns 1 share"]
    B --> C["withdrawAmount is 1 ether in 18-decimal units"]
    C --> D["VULN transfers that integer as raw USDC"]
    D --> E["Caller receives 1e18 raw units instead of 1e6"]
    C --> F["Control divides by 10 to the 12"]
    F --> G["Control pays 1 USDC"]
```

## Impact

The caller receives `1e18` raw USDC, which is 1e12 USDC, for a share that represents 1 USDC. The extra `1e18 - 1e6` raw units are other depositors' funds. The strategy's raw balance falls by `1 ether` while its 18-decimal accounting only retired one token. The control pays `1e6` and leaves `1000 ether - 1e6` raw units in the strategy.

## Remediation

Scale `withdrawAmount` from 18 decimals to the token's decimals before `_undeploy`, `_withdraw`, and the debt and swap helpers listed in H-04. The team's mitigation aligns the vault decimals with the underlying token so the conversion is not required on every path.

## Fix

**Scale the 18-decimal withdraw amount down to USDC's decimals before paying it out.** `_undeploy`
divides `withdrawAmount` by `10 ** (18 - usdc.decimals())` before the transfer and returns that
raw amount. The books (`totalAssets`, `totalSupply`) stay in 18 decimals; the storage layout and
the interface are unchanged.

```diff
     function _undeploy(uint256 amount) internal returns (uint256) {
-        // @> VULN: withdrawAmount is 18-decimal and _undeploy spends it as raw USDC (6 decimals)
+        amount = amount / 10 ** (18 - usdc.decimals()); // FIX: 18-decimal withdrawAmount -> raw USDC units
         require(usdc.transfer(msg.sender, amount), "pull");
         return amount;
     }
```

**Why it stops the exploit.** `redeem(1 ether)` still computes `withdrawAmount = 1 ether` and
retires one 18-decimal token from `totalAssets`. The payment is now `1 ether / 1e12 = 1e6` raw
units, 1 USDC, instead of `1e18`. The run's check that it got `1 ether` (`require(got == 1 ether)`)
reverts with `got`, the whole run is rolled back, the exploit holds 0 USDC and the strategy keeps
its `1000 ether` of raw units. The same redeem made directly by the share holder pays `1e6` and
leaves `1000 ether - 1e6` in the strategy.

**Provenance.** H-04 point 2 says the withdraw path receives an 18-decimal amount and must convert
it to the token's decimals before withdrawing; the patch adds that conversion at the one place this
model pays out, with the factor taken from `usdc.decimals()`. BakerFi's shipped mitigation
([baker-fi/bakerfi-contracts PR 24](https://github.com/baker-fi/bakerfi-contracts/pull/24)) took
the report's broader recommendation instead: it removed the `SYSTEM_DECIMALS` (18) normalization
from the strategy's position, so `totalAssets()` is in the token's native decimals, and made the
vault's `decimals()` follow the asset. In this model `totalAssets` is seeded directly as an
18-decimal number, so PR 24's native-decimal books have no one-line equivalent here; scaling on
the way out removes the same mismatch where the money moves.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions.sol](patch/src/test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions.sol);
[test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions_patch.sol](test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeems_1e12_times_the_fair_usdc` (control, original code) | PASS: 1 share pays `1e18` raw, fair `1e6`; strategy left with `999 ether` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `got`; exploit holds 0 USDC, strategy keeps `1000 ether` raw; a direct `redeem(1 ether)` pays `1e6` |
| `test_patched_redeemPaysTokenDecimals` (functionality) | PASS: 1000 shares backed by 1500 USDC; 10 shares pay `15e6`, the other 990 pay `1485e6`, strategy emptied exactly |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed strategy. "Go to the fix" stops on the line in `_undeploy` that scales
the amount to 6 decimals.

## How to reproduce

```bash
cd 49643-h-04-there-are-multiple-issues-with-the-decimal-conversions_exp
forge test -vv
```

`test_exploit_redeems_1e12_times_the_fair_usdc` asserts a `1e18` payout against a `1e6` fair amount. `test_control_scales_18_to_6_and_pays_1_usdc` asserts a `1e6` payout. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions.md
- Contest: https://code4rena.com/reports/2024-12-bakerfi-invitational
- Mitigation: https://github.com/baker-fi/bakerfi-contracts/pull/24
