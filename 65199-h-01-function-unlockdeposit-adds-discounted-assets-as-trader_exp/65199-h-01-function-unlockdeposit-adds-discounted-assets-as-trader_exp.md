# Ostium: `unlockDeposit()` socializes deposit discounts into trader PnL, leaving the vault insolvent

> **Vulnerability classes:** vuln/accounting · vuln/insolvency
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the discount-socialization block of `unlockDeposit()` is reproduced **verbatim** (marked `@>`) alongside the verbatim gToken price math, with faithful minimal doubles (ERC20 asset, share ledger, locked-deposit NFT); local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Ostium-security-review_2025-09-14.md -->

## Root cause

When a locked deposit unlocks, the discount it was granted must be socialized so each share's redemption value drops accordingly. Ostium's `unlockDeposit()` instead adds the per-token discount (`accPnlDelta`) to `accPnlPerTokenUsed` — the *trader* profit-and-loss accumulator — and then calls `updateShareToAssetsPrice()`, which only marks the price down while that accumulator is **positive**. The vulnerable block, reproduced verbatim:

```solidity
        int256 accPnlDelta = d.assetsDiscount.mulDiv(PRECISION_18, totalSupply(), Math.Rounding.Ceil).toInt256();

        accPnlPerToken += accPnlDelta;
        if (accPnlPerToken > maxAccPnlPerToken().toInt256()) {
            revert NotEnoughAssets();
        }

        lockedDepositNft.burn(depositId);

@>      accPnlPerTokenUsed += accPnlDelta;
        updateShareToAssetsPrice();
```

`accPnlPerTokenUsed` tracks net trader PnL and is the healthy vault's *negative* number (traders net-losing ⇒ vault over-collateralized). `updateShareToAssetsPrice()` computes `maxAccPnlPerToken() - (accPnlPerTokenUsed > 0 ? accPnlPerTokenUsed : 0)`, so while the accumulator stays `<= 0` the discount added on the marked line changes the price by nothing. The discounted shares remain in `totalSupply()` but their redemption value is never priced down, so `totalSupply() * shareToAssetsPrice` exceeds the assets actually backing them. The fix is to distribute the discount through `accRewardsPerToken`, which feeds the price unconditionally.

## Why it's exploitable here

Following the reproduced scenario (all amounts 18-decimal):

1. Alice LPs `800e18` at price `1.0` → `800e18` shares; the vault holds `800e18`.
2. Traders net-lose `100e18`; the vault now holds `900e18` backing `800e18` shares — a `100e18` solvency buffer, `accPnlPerTokenUsed = -0.125e18`, price clamps at `1.0`.
3. Bob makes a locked deposit of `100e18` real assets plus a `120e18` discount → `220e18` shares are minted at price `1.0`. Supply is now `1020e18`; the vault holds `1000e18`.
4. Unlock runs the verbatim block: `accPnlDelta ≈ 0.1176e18` is added to `accPnlPerTokenUsed`, moving it to `-0.0074e18` — still `<= 0`, so `updateShareToAssetsPrice()` leaves the price at `1.0`.
5. Now `supply * price = 1020e18` while the vault holds only `1000e18`: a `20e18` insolvency shortfall. Correct socialization would have dropped the price to `~0.882e18` (market cap `~900e18 <= 1000e18`), keeping the vault solvent. The shortfall is minted to the sink as the concrete harm.

## Attack path

```mermaid
flowchart TD
  S0["SafeCast provides the int cast"]
  S1["Rewards accumulator the fix targets"]
  S2["Vault deploys locked-deposit NFT"]
  S3["Price drops only on positive PnL"]
  S4["Trader losses drive PnL negative"]
  H["Discount never priced in — vault left insolvent (supply*price > assets)"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L58** — SafeCast provides the int cast: Setup: the SafeCast library reproduces OpenZeppelin's `.toInt256()`, the exact cast the verbatim vulnerable line applies to the discount delta.
2. **L151** — Rewards accumulator the fix targets: Setup: `accRewardsPerToken` feeds the share price unconditionally via `maxAccPnlPerToken()` — the accumulator the discount should have gone into.
3. **L167** — Vault deploys locked-deposit NFT: Setup: the constructor deploys the locked-deposit NFT that is minted on `makeLockedDeposit` and burned when a matured deposit later unlocks.
4. **L195** — Price drops only on positive PnL: `updateShareToAssetsPrice()` subtracts `accPnlPerTokenUsed` from the price only when it is positive, so a non-positive accumulator leaves the price frozen.
5. **L219** — Trader losses drive PnL negative: Setup: socialized trader losses push `accPnlPerTokenUsed` below zero — the healthy over-collateralized state where the price clamps at its max.
6. **L252** — Compute the per-token discount: The verbatim unlock block computes `accPnlDelta`: the unlocking deposit's discount spread across every share, ceil-rounded.
7. **L261** — Discount added to trader-PnL accumulator: Root cause: the discount is added to `accPnlPerTokenUsed` (trader PnL), not `accRewardsPerToken`; while it stays <=0 the price never drops, so supply*price > assets.

## Fix

**Socialize the unlocked discount through the price base, not trader PnL.** `unlockDeposit()` no
longer adds the discount to `accPnlPerToken` / `accPnlPerTokenUsed`. It books the per-token
discount in a new `accDiscountsPerToken`, appended after the last state variable, and
`maxAccPnlPerToken()` subtracts it from `PRECISION_18 + accRewardsPerToken`. The
`NotEnoughAssets` check stays, rewritten so it does not write trader PnL. No existing variable is
moved or retyped; the interface only gains the `accDiscountsPerToken` getter.

```diff
     mapping(uint256 => LockedDeposit) public lockedDeposits;
-
+    uint256 public accDiscountsPerToken; // FIX (appended): 1e18 — socialized locked-deposit discounts, the negative side of accRewardsPerToken
     constructor(MiniToken asset_) {

     function maxAccPnlPerToken() public view returns (uint256) {
-        return PRECISION_18 + accRewardsPerToken; // PRECISION_18
+        return PRECISION_18 + accRewardsPerToken - accDiscountsPerToken; // PRECISION_18; FIX: discounts lower the rewards side of the price base
     }

         int256 accPnlDelta = d.assetsDiscount.mulDiv(PRECISION_18, totalSupply(), Math.Rounding.Ceil).toInt256();
 
-        accPnlPerToken += accPnlDelta;
-        if (accPnlPerToken > maxAccPnlPerToken().toInt256()) {
+        // FIX: trader PnL (accPnlPerToken) is no longer touched; the lowered price base must still cover it
+        if (accPnlDelta + (accPnlPerToken > 0 ? accPnlPerToken : int256(0)) > maxAccPnlPerToken().toInt256()) {
             revert NotEnoughAssets();
         }
 
         lockedDepositNft.burn(depositId);
 
-        accPnlPerTokenUsed += accPnlDelta; // @> VULN: socializes the discount into the TRADER-PnL accumulator ...
+        accDiscountsPerToken += uint256(accPnlDelta); // FIX: distribute the discount through the rewards side of maxAccPnlPerToken(), which feeds the price unconditionally
         updateShareToAssetsPrice();
```

**Why it stops the exploit.** The harm needs the unlock to leave the share price at `1.0` while
the 220e18 discounted shares stay in supply. `updateShareToAssetsPrice()` subtracts trader PnL
only when it is positive, but it always uses `maxAccPnlPerToken()`. With the discount booked
there, the unlock lowers the price by `ceil(120e18 * 1e18 / 1020e18)` = 0.117647e18, from `1.0`
to `0.882352941176470588`. The market cap becomes 899.99999999999999976e18, below the 1000e18 the
vault holds, and `accPnlPerTokenUsed` stays at the traders' -0.125e18. The run's first harm check
(`require(priceAfter == priceBefore)`) reverts with `price changed: bug absent`, the run is
rolled back and the sink gets 0 INSOLV.

**Provenance.** Pashov Audit Group's recommendation for H-01: distribute the discounted assets by
decreasing `accRewardsPerToken`. Ostium acknowledged the finding without a fix, and
`unlockDeposit()` in [0xOstium/smart-contracts-public](https://github.com/0xOstium/smart-contracts-public/blob/main/src/OstiumVault.sol)
(v1.5.0, May 2026) still adds the discount to `accPnlPerToken` and `accPnlPerTokenUsed`.
`accRewardsPerToken` is a `uint256` (in Ostium's vault and here), and in this run it is 0, so a
literal `accRewardsPerToken -= delta` would underflow and make every unlock revert while
discounts exceed the rewards distributed so far. The patch keeps the intent with a separate
accumulator that `maxAccPnlPerToken()` subtracts next to `accRewardsPerToken`, the signed form of
decreasing it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader.sol](patch/src/test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader.sol);
[test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader_patch.sol](test/65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unlockDeposit_leavesVaultInsolvent` (control, original code) | PASS: price stays 1.0, market cap 1020e18 vs 1000e18 assets, 20e18 INSOLV marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `price changed: bug absent`, 0 INSOLV marked; the same steps leave price 0.8824 and market cap 900e18 within 1000e18 assets |
| `test_patched_unlockSocializesDiscountAndVaultStillWorks` (functionality) | PASS: price drops by exactly the per-token discount, trader PnL unchanged, Bob gets his 220e18 shares, NFT burned, a later deposit is priced at 0.8824 |
| `test_patched_sameResultWithZeroPnl` (functionality) | PASS: with trader PnL at 0 the price is 0.9, as on the original code; market cap 900e18 = assets |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the line that books the discount in
`accDiscountsPerToken`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 65199-h-01-function-unlockdeposit-adds-discounted-assets-as-trader_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a matured discounted deposit unlocks, the discount is socialized into the trader-PnL accumulator, the share price is never marked down, and the vault is left insolvent by `20e18`**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
