# A Zaros trader flips a long into a larger short while the market is disabled and posts 2,000 USDC

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi.md -->
<!-- date: 2024-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 2,000 USDC of LP funds posted to a short the trader cannot initially margin |
| **Vulnerable contract** | `Position.isIncreasing` |
| **Attacker EOA** | `0x0000000000000000000000000000000000037973` (the trader) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | A flip through zero is classified as a decrease |

## TL;DR

`isIncreasing` returns true only when `sizeDelta` has the same sign as the open size. A long of +1 with `sizeDelta` of -3 becomes a short of -2, and the function returns false. The disabled-market check is skipped, and the fill uses the 5 percent maintenance margin instead of the 10 percent initial margin. The trader has 150 USDC. Maintenance on the new 2,000 notional is 100, initial is 200, so the order fills and the engine posts 2,000 USDC of LP funds into the short escrow. Treating a sign change as an increase reverts the fill and leaves the escrow empty.

## Background

Cyfrin's July 2024 Zaros contest. When a market or its settlement is disabled, the protocol still wants open positions to be able to shrink or close, and it wants to reject new risk. The helper that makes that decision only looks at the sign of `sizeDelta`, not at `size + sizeDelta`.

## The vulnerable code

```solidity
function isIncreasing(uint128 tradingAccountId, uint128 marketId, int128 sizeDelta) public view returns (bool) {
    Data storage self = positions[tradingAccountId][marketId];
    // @> VULN: isIncreasing ignores a flip through zero, so size + sizeDelta can grow risk in the opposite direction
    return self.size == 0 || (self.size > 0 && sizeDelta > 0) || (self.size < 0 && sizeDelta < 0);
}
```

`self.size` is +1e18 and `sizeDelta` is -3e18. Neither same-direction clause matches, and the size is not zero, so the return value is false. The new size is -2e18.

## Root cause

"Not the same sign" includes both a genuine reduction and a flip that opens a larger position on the other side. The second case is new risk. It is checked with the looser maintenance margin and it bypasses the disabled-market guard.

## Preconditions

- The trader is long 1 unit with 150 USDC of collateral.
- The market and settlement are disabled. That is the state in which new increases are supposed to revert.
- Mark price is 1,000 USDC per unit, so a short of 2 is 2,000 USDC of notional.
- The engine holds 2,000 USDC of LP funds to post as the other side.

## Attack walkthrough

1. The trader submits `sizeDelta` -3 against a long of +1.
2. `isIncreasing` returns false.
3. The disabled-market require is skipped.
4. Required margin is the 100 USDC maintenance number, not the 200 USDC initial number. Collateral of 150 passes.
5. The position is now -2. The engine transfers 2,000 USDC into the short escrow.
6. The control returns true for the same flip, reverts with "market disabled", leaves the long at +1, and posts nothing.

## Diagrams

```mermaid
flowchart TD
    A["Trader is long 1 with 150 USDC. Market and settlement are disabled"] --> B["Trader sends sizeDelta -3"]
    B --> C["VULN: isIncreasing returns false because the signs differ"]
    C --> D["Disabled-market check is skipped and maintenance margin of 100 is used"]
    D --> E["Position becomes short 2 and 2,000 USDC is posted to escrow"]
    B --> F["Control treats the sign flip as an increase"]
    F --> G["Control reverts market disabled. Escrow stays empty"]
```

## Impact

LP funds of 2,000 USDC are locked into a short the disabled market was supposed to reject. The trader's 150 USDC is below the 200 USDC initial margin that an increase requires, so the escrow is backing a position the protocol's own margin rule would not have opened. The control posts 0 and leaves the long unchanged.

## Remediation

Return true from `isIncreasing` when `size + sizeDelta` is zero-crossing or when the absolute size grows, including a flip from long to short or short to long. Keep the disabled-market and initial-margin checks on that path.

## Fix

**Count a position flip that ends larger on the other side as an increase.** `isIncreasing`
now returns true when the position is opened or its absolute size grows:
`_abs(size + sizeDelta) > _abs(size)`, using the contract's existing `_abs` helper. This is the
rule Zaros shipped as `Position.isNotionalValueIncreasing`
([Zaros part-2 code, Position.sol](https://github.com/Cyfrin/2025-01-zaros-part-2/blob/35deb3e92b2a32cd304bf61d27e6071ef36e446d/src/perpetuals/leaves/Position.sol#L150-L175)).
Only the return line changes; the function name, interface and storage layout stay the same.

```diff
     function isIncreasing(uint128 tradingAccountId, uint128 marketId, int128 sizeDelta) public view returns (bool) {
         Data storage self = positions[tradingAccountId][marketId];
-        // @> VULN: isIncreasing ignores a flip through zero, so size + sizeDelta can grow risk in the opposite direction
-        return self.size == 0 || (self.size > 0 && sizeDelta > 0) || (self.size < 0 && sizeDelta < 0);
+        // FIX: compare absolute sizes, so a flip that ends larger on the other side is an increase
+        return self.size == 0 || _abs(self.size + sizeDelta) > _abs(self.size);
     }
```

**Why it stops the exploit.** The attack relies on the flip from a long of 1 to a short of 2
being classified as a decrease. With the fix the new absolute size (2) is compared with the old
one (1), so `isIncreasing` returns true. `fillOrder` takes the increase path, and the
disabled-market require reverts the order with `market disabled` before any margin check or
transfer. The long stays at 1 and the escrow receives 0 of the 2,000 USDC. With the market
enabled the same flip is allowed, but against the 200 USDC initial margin instead of the 100
maintenance margin.

**Provenance.** The finding recommends adding a `size + sizeDelta` sign check to each
same-direction clause. Zaros replaced the helper instead: `isNotionalValueIncreasing` returns
`size == 0 || |size + sizeDelta| > |size|`, and `SettlementBranch._fillOrder` uses it both for the
disabled-market check and for choosing the maintenance margin (code as published for the
January 2025 Zaros part-2 contest). The patch follows the shipped rule. It differs from the
recommendation, and from the Remediation section above, in one case: a flip that ends
*smaller* on the other side (long 1 to short 0.5) reduces exposure and is still treated as a
decrease.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi.sol](patch/src/test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi.sol);
[test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi_patch.sol](test/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_flip_opens_a_short_while_the_market_is_disabled` (control, original code) | PASS: short of 2, 100 USDC maintenance requirement, 2,000 USDC posted to escrow |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `market disabled`; long stays at 1, escrow holds 0 |
| `test_patched_reduceAndCloseWhileDisabled` (functionality) | PASS: while disabled, long 1 reduces to 0.5 (25 USDC maintenance margin) and closes; a same-direction increase still reverts |
| `test_patched_flipWhileEnabledUsesInitialMargin` (functionality) | PASS: enabled market, the flip reverts with `margin` on 150 collateral and fills on 250 against a 200 USDC initial margin, posting 2,000 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed engine. "Go to the fix" stops on the absolute-size comparison inside
`fillOrder`, which now returns true for the flip.

## How to reproduce

```bash
cd 37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi_exp
forge test -vv
```

`test_exploit_flip_opens_a_short_while_the_market_is_disabled` asserts a short of 2, a 100 USDC maintenance requirement, and 2,000 USDC in escrow. `test_control_sign_flip_is_rejected_while_disabled` asserts the flip reverts and the escrow stays empty. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37973-inadequate-checking-of-isincreasing-when-trader-adjusts-posi.md
- Blamed lines: https://github.com/Cyfrin/2024-07-zaros/blob/d687fe96bb7ace8652778797052a38763fbcbb1b/src/perpetuals/leaves/Position.sol#L155-L162
