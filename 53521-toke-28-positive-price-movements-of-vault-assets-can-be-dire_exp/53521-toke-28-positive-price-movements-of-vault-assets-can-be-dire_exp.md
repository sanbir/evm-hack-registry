# Tokemak: a 100 ether price move is skimmed on withdraw

> **Vulnerability classes:** vuln/defi · vuln/oracle · vuln/logic

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC.
> PoC: [test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_exp.sol](test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire.md -->
<!-- date: 2024-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 ether of unsynced asset-A appreciation (50 A priced at 2 ether) |
| **Protocol** | Tokemak Autopool |
| **Bug class** | Stale cached debt plus minAmountOut of 0 |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire.md) |
| **Report** | [Hexens Tokemak, TOKE-28](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2024-07-22-Tokemak.md) |
| **Chain / block / date** | Ethereum model · block 0 · 2024-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

Asset A has doubled to 2 ether, but `updateDebtReport` has not run, so the Autopool still prices 100 dvA shares at 100 ether. Withdrawing 100 ether burns all of those shares. The destination swap is called with `minAmountOut = 0`, so a sandwiched fill can return only the stale 100 ether. The other 100 ether is skimmed. Passing `minAmountOut` of the fair 200 ether reverts and nothing is taken.

## The vulnerable code

```solidity
uint256 price = dest.cachedPrice(); // still 1 ether; updateDebtReport was not called
uint256 dvShares = assets * 1 ether / price;
// @> VULN: minAmountOut is hardcoded to 0, so the stale cached fill is accepted
got = dest.withdrawBaseAsset(dvShares, 0);
```

## Root cause

Withdrawal sizing uses the cached debt price, and the destination swap does not enforce a minimum out. After a positive price move the pool liquidates dvA as if it were still worth 1 ether, and the swap is allowed to fill at that stale price. The difference between the true 2 ether price and the cached 1 ether price leaves the pool.

## Preconditions

- The caller holds 100 Autopool shares and withdraws 100 ether of assets. No admin role is required.
- The destination vault holds 100 dvA. Cached price is 1 ether. True price is 2 ether, so the position is worth 200 ether.
- `updateDebtReport` has not been called.
- The swap's `minAmountOut` is 0.

## Attack walkthrough

1. Read cached price 1 ether and burn 100 dvA for a 100 ether withdrawal.
2. Call the destination swap with minAmountOut 0.
3. Value the same shares at the true price: 200 ether.
4. Accept a fill of 100 ether because 100 >= 0.
5. Send the 100 ether difference out as skim.
6. Forward only the stale 100 ether to the withdrawer.

## Diagrams

```mermaid
flowchart TD
  A["Cached price of A is 1 ether"] --> B["Withdraw 100 ether burns 100 dvA"]
  B --> C["VULN: swap minAmountOut is 0"]
  C --> D["Fill pays the stale 100 ether"]
  D --> E["100 ether of appreciation is skimmed"]
```

## Impact

100 ether that should have remained as surplus (or accrued to shareholders at the synced 1.1 share rate) is taken on a permissionless withdraw. The control reverts when minAmountOut is the fair 200 ether, and the vault still holds all 200 ether.

## Remediation

Do not call the destination swap with minAmountOut 0. Set it from the synced asset price, or update the debt report before sizing the withdrawal.

## Fix

**Recoup unsynced positive price moves on Autopool withdraw.** After `withdrawBaseAsset`, Autopool prices the burned dvA at the live price, keeps any unsynced gain in the pool, and reverts if the withdrawer cannot be paid the requested assets. Storage layout and the `withdraw(uint256)` interface stay the same. DestinationVault still swaps with `minAmountOut` 0. This is the fix Tokemak shipped ([commit 72a9482](https://github.com/Tokemak/v2-core-pub/commit/72a9482351469843a65c90bfbab7426318e6f6bf)).

```diff
         uint256 dvShares = assets * 1 ether / price; // S:dv
-        // @> VULN: minAmountOut is hardcoded to 0, so the stale cached fill is accepted
+        // Destination still swaps with minAmountOut 0; recoup prices the burn live.
         got = dest.withdrawBaseAsset(dvShares, 0); // S:vuln
+        uint256 cachedValue = dvShares * price / 1 ether;
+        uint256 liveValue = dvShares * dest.truePrice() / 1 ether;
+        uint256 recoup;
+        if (liveValue > cachedValue) {
+            recoup = liveValue - cachedValue;
+        }
+        if (got > cachedValue) {
+            uint256 surplus = got - cachedValue;
+            got = cachedValue;
+            recoup = recoup > surplus ? recoup - surplus : 0;
+        }
+        if (recoup > 0) {
+            require(got >= recoup, "recoup");
+            got -= recoup;
+        }
+        require(got >= assets, "too few assets");
         eth.transfer(msg.sender, got); // S:user
```

**Why it stops the exploit.** The same withdraw still burns 100 dvA against the stale 1 ether cache and still accepts the sandwiched 100 ether fill. Recoup then prices those shares at the live 2 ether, takes the 100 ether fill, and `got` is 0. `require(got >= assets)` reverts with `too few assets`, which rolls back the burn, the payout, and the 100 ether skim. The vault keeps 200 ether and the sink balance stays 0.

**Provenance.** Hexens marked TOKE-28 Fixed and named Tokemak tree `7e29c07` as the audit fix ([Hexens report](https://hexens.io/audit-reports/tokemak-autopilot-core-contracts-may-2024)). That commit only drops an unused return on `DestinationVault.setRecoupMaxCredit`. The withdraw change is the parent [commit 72a9482](https://github.com/Tokemak/v2-core-pub/commit/72a9482351469843a65c90bfbab7426318e6f6bf): `AutopoolDebt._withdrawAssets` prices the burned tokens with the live oracle, recoups an unsynced positive move into idle, and reverts `PositivePriceRecoupNotCovered` or `TooFewAssets` if the recoup cannot be covered. DestinationVault still calls `swapForQuote` with `minAmountOut` 0. Hexens had recommended a non-zero `minAmountOut` or async withdrawals; the patch follows the shipped recoup. `recoupMaxCredit` (default 150 bps) is omitted: a 100% unsynced move still recoups far more than that credit. The PoC uses `dest.truePrice()` as the live valuation in place of `rootPriceOracle.getPriceInEth`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire.sol](patch/src/test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire.sol); [test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_patch.sol](test/53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_patch.sol) runs the same attack against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_staleDebtAndZeroMinSkims100Ether` (control, original code) | PASS: withdrawer paid 100 ether, 100 ether skimmed to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `too few assets`; vault keeps 200 ether, sink 0, dvA unburned |
| `test_patched_withdrawAfterDebtReportPaysAssets` (functionality) | PASS: after the cached price is synced to 2 ether, withdraw pays 100 ether, burns 50 dvA, and skims nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Autopool. "Go to the fix" stops on the `too few assets` check that now reverts.

## How to reproduce

```bash
cd 53521-toke-28-positive-price-movements-of-vault-assets-can-be-dire_exp
forge test -vv
```

`run()` is the harm path. The control test uses the corrected comparison or guard and does not produce the loss number.
