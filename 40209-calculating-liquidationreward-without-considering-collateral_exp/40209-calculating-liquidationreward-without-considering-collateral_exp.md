# Cryptex: liquidationReward pays a 6-decimal collateral as if it had 18 decimals

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40209-calculating-liquidationreward-without-considering-collateral.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Liquidator receives 1e18 raw USDC units for 1 TCAP. The fair 6-decimal amount is 1e6. The vault is emptied |
| **Vulnerable contract** | `LiquidationLib.liquidationReward` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | reward formula omits collateral decimals |

## TL;DR

`liquidationReward` computes `burnAmount * tcapPrice * (1e18 + penalty) / collateralPrice / 1e18` and never scales by the collateral's decimals. Burning 1 TCAP priced at $1 against $1 USDC returns `1e18` raw units instead of `1e6`. The vault, seeded with that buggy amount, pays all of it to the liquidator.

## The vulnerable code

```solidity
function liquidationReward(uint256 burnAmount, uint256 tcapPrice, uint256 collateralPrice, uint64 liquidationPenalty) public pure returns (uint256) {
    return burnAmount * tcapPrice * (1e18 + liquidationPenalty) / collateralPrice / 1e18; // @> VULN: ignores collateral decimals
}
```

The Cantina fix multiplies by `10 ** collateralDecimals` and divides by `10 ** 18`:

```diff
- return burnAmount * tcapPrice * (1e18 + liquidationPenalty) / collateralPrice / 1e18;
+ return burnAmount * tcapPrice * (1e18 + liquidationPenalty) * 10 ** collateralDecimals / collateralPrice / 1e18 / 10 ** 18;
```

## Root cause

TCAP amounts and both prices are 18-decimal wads. Dividing only by `collateralPrice` and `1e18` leaves an 18-decimal token amount. USDC has 6 decimals, so the same number is `1e12` times too many units. The control with `collateralDecimals = 6` returns `1e6`.

## Preconditions

- Collateral is USDC, 6 decimals, price `1e18` per token.
- The liquidator burns `1e18` TCAP units at `tcapPrice = 1e18` with a zero penalty.
- The vault holds `1e18` raw USDC units, which is exactly the buggy reward.

## Attack walkthrough

1. `CollateralVault.liquidate` asks `LiquidationLib` for the reward.
2. The return expression yields `1e18`.
3. The vault transfers that balance to the liquidator.
4. The fair amount, scaled by `10 ** 6 / 10 ** 18`, is `1e6`.
5. The vault balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Liquidator burns 1 TCAP against USDC"] --> B["liquidationReward divides only by price and 1e18"]
    B --> C["VULN returns 1e18 raw units"]
    C --> D["Vault transfers the whole reward"]
    D --> E["Liquidator holds 1e18 and the vault is empty"]
    B --> F["Control multiplies by 10 to the 6"]
    F --> G["Fair reward is 1e6"]
```

## Impact

The liquidator is paid `1e18` raw USDC units, which is `1e12` whole tokens, for one dollar of TCAP. Every other depositor in that collateral vault funds the difference. With a 6-decimal collateral the overpayment is `10 ** (18 - decimals)`.

## Fix

**Scale the liquidation reward to the collateral's decimals.** `liquidationReward` takes a new
`collateralDecimals` argument and rescales its 18-decimal result by
`10 ** collateralDecimals / 10 ** 18`, and `CollateralVault.liquidate` passes `token.decimals()`.
Nothing else changes: no storage is added, and `liquidate` keeps its signature. This is the fix
Cryptex shipped in [tcapv2.0 PR 9](https://github.com/cryptexfinance/tcapv2.0/pull/9).

```diff
 contract LiquidationLib {
-    function liquidationReward(uint256 burnAmount, uint256 tcapPrice, uint256 collateralPrice, uint64 liquidationPenalty)
+    function liquidationReward(uint256 burnAmount, uint256 tcapPrice, uint256 collateralPrice, uint64 liquidationPenalty, uint8 collateralDecimals)
         public
         pure
         returns (uint256)
     {
-        return burnAmount * tcapPrice * (1e18 + liquidationPenalty) / collateralPrice / 1e18; // @> VULN: S3 no collateral decimals
+        return burnAmount * tcapPrice * (1e18 + liquidationPenalty) / collateralPrice / 1e18 * 10 ** collateralDecimals / 10 ** 18; // FIX: scale from TCAP's 18 decimals to the collateral's
     }
 }

     function liquidate(uint256 burnAmount, uint256 tcapPrice, uint256 collateralPrice, uint64 penalty)
         external
         returns (uint256 reward)
     {
-        reward = lib.liquidationReward(burnAmount, tcapPrice, collateralPrice, penalty); // S2
+        reward = lib.liquidationReward(burnAmount, tcapPrice, collateralPrice, penalty, token.decimals()); // S2 FIX: pass the collateral's decimals
         token.transfer(msg.sender, reward); // S4
     }
```

**Why it stops the exploit.** The harm is the 18-decimal payout: 1 TCAP at $1 against $1 USDC
was priced at 1e18 raw USDC units. With the fix the 18-decimal result is multiplied by `10 ** 6`
and divided by `10 ** 18`, so the vault pays 1e6 raw units, one dollar of USDC. The run's check
that it was paid the buggy 1e18 (`require(paid == 1e18)`) reverts with `buggy reward` and the whole
run is rolled back: the liquidator holds 0 USDC and the vault keeps its 1e18 raw units.

**Provenance.** Cryptex PR 9 ("Cantina - #3+#6: Fix decimal issues") adds `collateralDecimals` to
`LiquidationLib.liquidationReward` and appends `* 10 ** collateralDecimals / 10 ** Constants.TCAP_DECIMALS`
after the original division. Its `Vault` passes an immutable `COLLATERAL_DECIMALS` read from the
collateral token's `decimals()` in the constructor. The patch uses the shipped formula and order of
operations, writes `TCAP_DECIMALS` as the literal `18`, and reads `token.decimals()` at the call
instead of caching it, so no other line moves. The diff quoted under "The vulnerable code" above is
Cantina's recommendation, which multiplies by `10 ** collateralDecimals` before dividing; the
shipped code divides first. The rest of PR 9 (health factor, interest and
`tokensRequiredForTargetHealthFactor`) addresses other findings and code this PoC does not model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40209-calculating-liquidationreward-without-considering-collateral.sol](patch/src/test/40209-calculating-liquidationreward-without-considering-collateral.sol);
[test/40209-calculating-liquidationreward-without-considering-collateral_patch.sol](test/40209-calculating-liquidationreward-without-considering-collateral_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_overpays_6_decimal_collateral` (control, original code) | PASS: paid 1e18 raw USDC units, fair 1e6, vault balance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy reward`; vault keeps 1e18, liquidator holds 0; the same liquidation prices at 1e6 |
| `test_patched_liquidationPaysFairReward` (functionality) | PASS: 6-decimal collateral pays 1e6 at $1, 1.1e6 with a 10% penalty, 3000e6 for TCAP at $3000; an 18-decimal collateral is paid 1.65e18, the same as the old formula |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same liquidation against the fixed code. "Go to the fix" stops on the reward formula that now
rescales to the collateral's 6 decimals.

## How to reproduce

```bash
cd 40209-calculating-liquidationreward-without-considering-collateral_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40209-calculating-liquidationreward-without-considering-collateral.md
- Report: https://cdn.cantina.xyz/reports/cantina_cryptex_sep2024.pdf
- Provenance: Cantina Cryptex review, September 2024. Function quoted in the finding as LiquidationLib.sol lines 17-19. Fixed in Cryptex PR 9.
