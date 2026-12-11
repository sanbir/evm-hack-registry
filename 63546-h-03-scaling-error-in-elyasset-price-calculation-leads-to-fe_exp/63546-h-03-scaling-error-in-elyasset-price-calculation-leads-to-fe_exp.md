# Elytra: Missing 1e18 scale collapses tempElyAssetPrice to 2 (far below the 18-decimal oldElyAssetP

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe.md -->

## Root cause

Missing 1e18 scale collapses tempElyAssetPrice to 2 (far below the 18-decimal oldElyAssetPrice 1e18), so the reward/fee branch never fires and the protocol permanently accrues 0 performance fee instead of the owed 100e18 per update.

```solidity
    function updateElyAssetPrice(uint256 totalValueInProtocol, uint256 elyAssetSupply) external {
        uint256 protocolFeeInHYPE;
        {
            uint256 tempElyAssetPrice = totalValueInProtocol / elyAssetSupply; // @> missing 1e18 scale: 18-dec/18-dec collapses price to a bare integer, always < oldElyAssetPrice
            if (tempElyAssetPrice > oldElyAssetPrice) {
                uint256 increaseInElyAssetPrice = tempElyAssetPrice - oldElyAssetPrice;
```

## Why it's exploitable here

Missing 1e18 scale collapses tempElyAssetPrice to 2 (far below the 18-decimal oldElyAssetPrice 1e18), so the reward/fee branch never fires and the protocol permanently accrues 0 performance fee instead of the owed 100e18 per update.

## Attack path

```mermaid
flowchart TD
  S0["Deploy vulnerable + fixed oracles"]
  S1["Wire the vulnerable oracle"]
  S2["Enter updateElyAssetPrice()"]
  S3["Missing 1e18 scale collapses price"]
  S4["Read back accrued fee — zero"]
  H["Missing 1e18 scale collapses tempElyAssetPrice to 2 (far below the 18-"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L130** — Deploy vulnerable + fixed oracles: Setup: deploy the buggy `ElytraOracleV1` alongside an identical fixed control, both with the same 18-decimal price state.
2. **L132** — Wire the vulnerable oracle: Setup: record the vulnerable oracle's address so the exploit can drive its price update directly.
3. **L58** — Enter updateElyAssetPrice(): Call the update with realistic 18-decimal inputs (totalValue 2000e18, supply 1000e18), a true price of 2.0.
4. **L62** — Missing 1e18 scale collapses price: Root-cause: `totalValueInProtocol / elyAssetSupply` omits the 1e18 scale, so the price is bare integer 2 instead of 2e18.
5. **L139** — Read back accrued fee — zero: Because 2 < the 18-decimal `oldElyAssetPrice` of 1e18, the reward/fee branch never fires and the accrued fee stays 0.
6. **L141** — Fixed path accrues the owed fee: The scaled fixed oracle on identical inputs computes price 2e18 and accrues the 100e18 performance fee the protocol is owed.

## Fix

**Scale the elyAsset price to 18 decimals before comparing it.** In `updateElyAssetPrice`,
`tempElyAssetPrice` is now `(totalValueInProtocol * 1e18) / elyAssetSupply`, on the same
18-decimal scale as `oldElyAssetPrice`. Only that line changes: the storage layout, the
interface and the fee formula below it are as before.

```diff
     function updateElyAssetPrice(uint256 totalValueInProtocol, uint256 elyAssetSupply) external {
         uint256 protocolFeeInHYPE;
         {
-            uint256 tempElyAssetPrice = totalValueInProtocol / elyAssetSupply; // @> missing 1e18 scale: 18-dec/18-dec collapses price to a bare integer, always < oldElyAssetPrice
+            uint256 tempElyAssetPrice = (totalValueInProtocol * 1e18) / elyAssetSupply; // FIX: scale the price to 18 decimals, like oldElyAssetPrice
             if (tempElyAssetPrice > oldElyAssetPrice) {
                 uint256 increaseInElyAssetPrice = tempElyAssetPrice - oldElyAssetPrice;
                 uint256 rewardInHYPE = (increaseInElyAssetPrice * elyAssetSupply) / 1e18;
```

**Why it stops the exploit.** The harm is the collapsed price: 2000e18 / 1000e18 = 2, never
above the stored 1e18, so the fee branch never runs and the protocol accrues 0. With the fix the
same inputs give 2e18 > 1e18, a 1000e18 reward and a 10% fee of 100e18, the amount the PoC's
correctly scaled reference oracle accrues. The PoC's `Exploit.run()` requires the oracle to
have accrued zero fee, so on the patched code it reverts with `vuln should accrue zero fee` and
nothing is marked as foregone at the sink (0 LOCKED-HYPE instead of 100e18).

**Provenance.** The Pashov Audit Group recommendation for H-03
([Elytra security review, 2025-07-10](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md)),
applied verbatim: `tempElyAssetPrice = (totalValueInProtocol * 1e18) / elyAssetSupply`. The report
marks the finding Resolved and names fix-review commit `0722d6f` of `ElytraProtocol/contracts`,
but that repository is not public, so the shipped diff could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe.sol](patch/src/test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe.sol);
[test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe_patch.sol](test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_scalingError_zeroesProtocolFee` (control, original code) | PASS: vulnerable oracle accrues 0, reference accrues 100e18, 100e18 foregone fee marked to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `vuln should accrue zero fee`; 0 marked to the sink; the patched oracle accrues 100e18 on the same inputs |
| `test_patched_feeAccruesOnlyOnPriceIncrease` (functionality) | PASS: no fee at a flat (1.0) or lower (0.9) price, 5e18 on a 5% rise, same fee as the reference oracle on every input |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the price line that now keeps its
18 decimals.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Missing 1e18 scale collapses tempElyAssetPrice to 2 (far below the 18-decimal oldElyAssetPrice 1e18), so the reward/fee branch never fires a**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
