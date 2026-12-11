# Plaza Finance: a 120 percent collateral threshold jumps the leverage claim from 238 to 210

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Leverage claim falls from 238 to 210 while TVL rises from 1190 to 1210 |
| **Vulnerable contract** | `Pool.getRedeemAmount` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Discontinuous redeem curve at the 120 percent threshold |

## TL;DR

`COLLATERAL_THRESHOLD` is 1_200_000, which is 120 percent at the contract's 1e6 precision. Below it, leverage is 20 percent of TVL. Above it, leverage keeps only `tvl - bondSupply * 100`. The report's pool has bond supply 10. TVL 1190 pays leverage 238. TVL 1210 pays 210. Leverage holders lose 28 while the collateral rises. A 125 percent threshold still uses the 20 percent branch at 1210 and pays 242.

## Background

Sherlock's December 2024 Plaza Finance contest, issue 895, reported by KupiaSec, makeWeb3safe, werulez99, and zraxx. `Pool.getRedeemAmount` in `plaza-evm/src/Pool.sol` switches formulas at `COLLATERAL_THRESHOLD`. The constants are `POINT_TWO = 200000`, `PRECISION = 1000000`, and `BOND_TARGET_PRICE = 100`.

## The vulnerable code

```solidity
if (collateralLevel <= COLLATERAL_THRESHOLD) { // @> VULN: 120% cliff, not the continuous 125%
    redeemRate = ((tvl * multiplier) / assetSupply);
} else if (tokenType == TokenType.LEVERAGE) {
    redeemRate = ((tvl - (bondSupply * BOND_TARGET_PRICE)) / assetSupply) * PRECISION;
} else {
    redeemRate = BOND_TARGET_PRICE * PRECISION;
}
```

The inputs are the report's: bond supply 10, leverage supply 10, deposit 10, ETH price 1, oracle decimals 0, market rate 0. `toBaseUnit` and `fromBaseUnit` divide and multiply by `10 ** decimals`, which is 1 when decimals are 0.

## Root cause

Eighty percent of 120 is 96, not 100. Crossing 120 percent therefore jumps the bond claim from at most 96 percent of a 120 TVL up to `bondSupply * 100`. The extra bond claim is taken from leverage. Continuity needs the switch at 125 percent, because 80 percent of 125 is 100.

## Preconditions

- Bond supply is 10 and leverage supply is 10.
- TVL moves from 1190 to 1210, so the collateral level moves from 119 percent to 121 percent.
- `marketRate` is 0, so it does not clip the redeem rate.

## Attack walkthrough

1. Quote a full leverage redemption at reserves 1190. The level is 1_190_000, the proportional branch runs, and the payout is 238.
2. Raise reserves to 1210. The level is 1_210_000.
3. The comparison fails and the leverage residual branch runs. The payout is 210.
4. The loss is 28. The same 1210 reserves under a 1_250_000 threshold return 242.

## Diagrams

```mermaid
flowchart TD
    A["TVL 1190 and bond supply 10"] --> B["Level is 119 percent"]
    B --> C["VULN 120 percent threshold still uses the 20 percent share"]
    C --> D["Leverage claim is 238"]
    D --> E["TVL rises to 1210"]
    E --> F["Level is 121 percent so leverage keeps only 210"]
    F --> G["Leverage loses 28 while collateral rose"]
    E --> H["A 125 percent threshold would still pay 242"]
```

## Impact

Leverage holders who could redeem 238 before the price increase can redeem only 210 after it. The 20 of new collateral does not reach them. It is absorbed, together with 28 of their previous claim, by the bond tranche's jump to the target price of 100. The 125 percent control pays 242, which is 20 percent of 1210.

## Remediation

Set `COLLATERAL_THRESHOLD` to 1_250_000 so the proportional branch stays active until the bond share of TVL actually meets the target price of 100.

## Fix

**Raise COLLATERAL_THRESHOLD to 125% so the redeem curve has no cliff.** The constant
`COLLATERAL_THRESHOLD` changes from `1200000` to `1250000`; the comparison in `getRedeemAmount`
is untouched apart from its comment. No storage, interface or other formula changes.

```diff
     uint256 internal constant POINT_EIGHT = 800000;
     uint256 internal constant POINT_TWO = 200000;
-    uint256 internal constant COLLATERAL_THRESHOLD = 1200000; // FIX: 1250000
+    uint256 internal constant COLLATERAL_THRESHOLD = 1250000; // FIX: 125%, where 80% of TVL equals the bond target price
     uint256 internal constant PRECISION = 1000000;
     uint256 internal constant BOND_TARGET_PRICE = 100;
```

```diff
         uint256 redeemRate;
-        if (collateralLevel <= COLLATERAL_THRESHOLD) { // @> VULN: 120% cliff, not the continuous 125%
+        if (collateralLevel <= COLLATERAL_THRESHOLD) { // FIX: switches at 125%, so both branches agree at the switch
             redeemRate = ((tvl * multiplier) / assetSupply); // @beat:below
         } else if (tokenType == TokenType.LEVERAGE) {
             redeemRate = ((tvl - (bondSupply * BOND_TARGET_PRICE)) / assetSupply) * PRECISION; // @beat:snap
```

**Why it stops the exploit.** At 125% collateral, 80% of TVL is exactly 100 per bond and 20% of
TVL is exactly `tvl - bondSupply * 100`, so the proportional branch and the target-price branch
meet at the switch. The run's second quote (TVL 1210, level 1_210_000) is now below the threshold
and stays on the 20% leverage curve: leverage is quoted 238 at TVL 1190 and 242 at TVL 1210, the
same 242 as the report's 125% control. The rise in collateral adds 4 to the leverage claim
instead of taking 28 away. The run's `loss = levBefore - levAfter` (238 - 242) underflows, so
`run()` reverts with `Panic(0x11)` and nothing is recorded. Sweeping TVL from 1000 to 1500, the
patched leverage quote never falls; the original drops from 240 to 200 between TVL 1200 and 1201.

**Provenance.** The recommendation of
[Sherlock issue 895](https://github.com/sherlock-audit/2024-12-plaza-finance-judging/issues/895):
use 125% instead of 120% for `COLLATERAL_THRESHOLD`. The issue is labelled *Sponsor Confirmed*
and *Won't Fix*; no fix commit is linked, and the audited `Pool.sol` still has `1200000`. The
patch applies the recommendation as stated.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120.sol](patch/src/test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120.sol);
[test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120_patch.sol](test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_leverage_loses_28_when_tvl_crosses_120` (control, original code) | PASS: leverage 238 at TVL 1190, 210 at TVL 1210, loss 28, 125% control 242 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Panic(0x11)`; leverage quotes 238 at TVL 1190 and 242 at TVL 1210 |
| `test_patched_leverageCurveContinuousAndMonotonic` (functionality) | PASS: 250 at 125%, 260 at 126%, 240 at both TVL 1200 and 1201; the quote never falls from TVL 1000 to 1500 |
| `test_patched_redeemQuotesStillCorrect` (functionality) | PASS: bond 80 at 100% and 100 above the threshold, leverage 200 at 100% and 1000 at 200%, zero bond supply still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Pool. "Go to the fix" stops on the second quote's threshold comparison,
where 121% now stays on the proportional branch.

## How to reproduce

```bash
cd 49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120_exp
forge test -vv
```

`test_leverage_loses_28_when_tvl_crosses_120` asserts 238, 210, a loss of 28, and a fair quote of 242. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120.md
- Sherlock issue 895: https://github.com/sherlock-audit/2024-12-plaza-finance-judging/issues/895
- Audited function: https://github.com/sherlock-audit/2024-12-plaza-finance/blob/main/plaza-evm/src/Pool.sol
