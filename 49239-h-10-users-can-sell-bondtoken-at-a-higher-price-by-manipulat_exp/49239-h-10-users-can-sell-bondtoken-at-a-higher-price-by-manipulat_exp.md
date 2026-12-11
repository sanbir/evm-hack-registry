# Plaza Finance: a leverage buy lifts BondToken over the 120% price

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 490 underlying taken from the pool above the fair 4400 redemption |
| **Vulnerable contract** | `Pool.getRedeemAmount` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the bond holder) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Collateral threshold uses a same-transaction TVL that a leverage purchase can push over 120% |

## TL;DR

`getRedeemAmount` pays BondToken 80% of TVL per token while `collateralLevel` is at or under 120%, and the full target price of 100 once it is over. On the report's pool (100 bond, 100 leverage, TVL 11000) a 50-bond redeem sits exactly on 120% and pays 4400. Buying 10 LeverageToken for 220 moves the level to 124.4%. The same 50 bonds then pay 5000, and selling the leverage back returns 110. Net cash is 4890, which is 490 more than the fair redemption. The other depositors fund that 490.

## Background

Sherlock's December 2024 Plaza Finance contest, issue 896 (H-10), reported by 056Security and others. Bond and leverage tokens share one TVL. The bond price is the discounted 80% share only while collateral is at or below 120% of the bond target. Above that line the bond price is hard-coded to the target price of 100. The protocol fixed the pricing in Convexity-Research/plaza-evm pull 155.

## The vulnerable code

```solidity
if (collateralLevel <= COLLATERAL_THRESHOLD) {
    redeemRate = (tvl * multiplier) / assetSupply;
} else if (tokenType == 1) {
    redeemRate = ((tvl - (bondSupply * BOND_TARGET_PRICE)) / assetSupply) * PRECISION;
} else {
    // @> VULN: collateralLevel above 120% pays BondToken the full target price of 100
    redeemRate = BOND_TARGET_PRICE * PRECISION;
}
```

`collateralLevel` for a bond redeem is `(tvl - depositAmount * 100) * 1e18 / ((bondSupply - depositAmount) * 100)`. It is computed from the TVL after the attacker's own leverage purchase, not from a snapshot taken before it.

The recommended direction from the contest is to change the price mechanism so a same-position leverage buy cannot select the target-price branch. Snapshotting `collateralLevel` before the buy keeps the 80% price:

```diff
- redeemRate = BOND_TARGET_PRICE * PRECISION;
+ redeemRate = (tvlBeforeBuy * POINT_EIGHT) / bondSupply;
```

## Root cause

The branch at the 120% line is a price, not a solvency check, and the input to the branch is the caller's own TVL. A holder who already has bonds can buy a little leverage, cross the line, redeem the bonds at 100, and sell the leverage back. The leverage sale is priced on the post-redemption pool, so most of the 220 comes back.

## Preconditions

- The pool matches issue 896: `levSupply` 100, `bondSupply` 100, TVL 11000.
- The attacker already holds 50 BondToken and 220 underlying.
- `BOND_TARGET_PRICE` is 100 and `COLLATERAL_THRESHOLD` is 120% (`1.2e18`).

## Attack walkthrough

1. Quote 50 BondToken. `collateralLevel` is exactly 120%. The price is `(11000 * 0.8) / 100 = 88`. The fair payout is 4400.
2. Buy 10 LeverageToken. The sub-threshold leverage price is 22, so the cost is 220. TVL is 11220 and `levSupply` is 110.
3. Redeem 50 BondToken. `collateralLevel` is `(11220 - 5000) / (50 * 100) = 124.4%`. The else branch pays 100 each, so 5000 underlying.
4. Sell the 10 LeverageToken. The above-threshold leverage price is `(6220 - 5000) / 110 = 11`. The sale returns 110.
5. Net cash is `-220 + 5000 + 110 = 4890`. The excess over 4400 is 490.
6. The control redeems the 50 bonds without the leverage buy and receives 4400.

## Diagrams

```mermaid
flowchart TD
    A["Pool TVL is 11000 with 100 bond and 100 leverage"] --> B["A 50 bond quote sits on 120 percent and pays 4400"]
    B --> C["Bob buys 10 LeverageToken for 220"]
    C --> D["VULN collateralLevel is 124.4 percent so each bond pays 100"]
    D --> E["50 bonds pay 5000 and the leverage sells back for 110"]
    E --> F["Net cash is 4890 which is 490 above the fair 4400"]
```

## Impact

The bond redeemer receives 4890 underlying. The fair redemption of the same 50 bonds is 4400, so the pool pays an extra 490 to that holder. That 490 is collateral that belonged to the remaining bond and leverage positions. The control, which does not buy leverage first, pays exactly 4400 and leaves the 80/20 split intact.

## Remediation

Do not let a same-sequence leverage purchase select the target-price branch. Price the bond redemption off the collateral level from before that purchase, which is the change tracked in plaza-evm pull 155.

## Fix

**Price a BondToken redeem off the pool's current collateral level.** In `getRedeemAmount`, a
bond redeem now computes `collateralLevel` as `tvl / (bondSupply * 100)`, the pool's level right
now, the same formula the leverage side already used. The post-redemption projection
`(tvl - amount * 100) / ((bondSupply - amount) * 100)` is gone. The 120% branches, the storage
layout and the interface are unchanged. This is the change in the Pool Plaza deployed on Base
([verified implementation](https://basescan.org/address/0x2b1e324298dfc7ecdc7ec928f8d42c6061be082d#code)).

```diff
         if (tokenType == 0) {
-            collateralLevel = ((tvl - (depositAmount * BOND_TARGET_PRICE)) * PRECISION)
-                / ((bondSupply - depositAmount) * BOND_TARGET_PRICE);
+            // FIX: price the redeem off the pool's current collateral level, not the post-redeem projection
+            collateralLevel = (tvl * PRECISION) / (bondSupply * BOND_TARGET_PRICE);
             assetSupply = bondSupply;
         } else {
```

**Why it stops the exploit.** The attack needs the 220 leverage buy to move the 50-bond redeem
over the 120% line. The projection turned TVL 11220 into `(11220 - 5000) / 5000 = 124.4%`. The
current level is `11220 / 10000 = 112.2%`, under the line, so the bonds keep the 80% price:
`11220 * 0.8 / 100 = 89.76` each, 4488 for 50, not 5000. The PoC's `run()` requires the 5000
payout, so it reverts with `manipulated bond payout` and the pool keeps its 11000. Run to the
end without that check, the same sequence nets 4418: 18 above the fair 4400, against 490 on the
original code. Those 18 are Bob's share, as a bond holder, of the 80% bond allocation of his own
220 deposit, minus what he loses on the leverage round trip.

**Provenance.** Sherlock records [plaza-evm pull 155](https://github.com/Convexity-Research/plaza-evm/pull/155)
as the fix for issue 896. That repository is private, so the patch takes the change from the
Pool implementation Plaza deployed on Base. It is the implementation behind the bondETH/levETH
pool proxy `0x7ca62a2dc82ca66c620a6a0ac4f986fd98959f6a`. Compared with the audited code, its
`getRedeemAmount` computes one `collateralLevel = (tvl * PRECISION) / (bondSupply * BOND_TARGET_PRICE)`
for both token types. The deployed code also moves `PRECISION` in the leverage redeem rate. That
is a separate rounding fix, so it is not adopted here. The deployed code keeps the step at 120%:
bonds are still paid 100 once the pool's current level is over the line. A leverage buy large
enough to lift the current level over 120% (50 LeverageToken for 1100 in this model) still nets
200 over the fair 4400. The fix removes the projection that let a 220 buy cross the line.
The Remediation section above describes pull 155 as a snapshot of the level from before the
leverage purchase; the deployed code takes no snapshot, it reads the current level.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat.sol](patch/src/test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat.sol);
[test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat_patch.sol](test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bond_redeemer_extracts_490_extra` (control, original code) | PASS: 50 bonds pay 5000, net cash 4890, 490 over the fair 4400 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `manipulated bond payout`; pool keeps 11000, 100 bonds, 100 leverage; Bob keeps 220 |
| `test_patched_sameSequencePaysSubThresholdPrice` (same calls, no asserting `require`s) | PASS: bonds pay 4488, leverage sells back for 150, net 4418 (18 over fair, not 490) |
| `test_patched_redeemsStillPriceBothBranches` (functionality) | PASS: 50 bonds at 110% pay 4400; 10 bonds at 132% pay 1000; 5 leverage bought for 56 and redeemed for 75 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the bond redeem's collateral level,
112.2% instead of the projected 124.4%.

## How to reproduce

```bash
cd 49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat_exp
forge test -vv
```

`test_exploit_bond_redeemer_extracts_490_extra` asserts the 4400 fair quote, the 5000 manipulated payout, the 110 leverage unwind, and the 490 excess. `test_control_without_leverage_buy_pays_4400` asserts the untouched path pays 4400. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat.md
- Sherlock issue 896: https://github.com/sherlock-audit/2024-12-plaza-finance-judging/issues/896
- Blamed lines: https://github.com/sherlock-audit/2024-12-plaza-finance/tree/main/plaza-evm/src/Pool.sol#L511-L518
- Fix: https://github.com/Convexity-Research/plaza-evm/pull/155
