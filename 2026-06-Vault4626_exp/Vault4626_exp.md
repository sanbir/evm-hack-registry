# Vault4626 — Donation of Non-Asset WETH Inflates totalAssets() and Is Paid Out on redeem()

> **Vulnerability classes:** vuln/defi/donation-attack · vuln/logic/incorrect-accounting · vuln/defi/flash-loan-attack

> **Reproduction:** offline Foundry project at [this folder](.). Trace: [output.txt](output.txt).
> Verified source: [src_Vault4626.sol](sources/Vault4626_D08579/src_Vault4626.sol) (implementation) behind
> proxy [`0x72dbAA8A…`](https://basescan.org/address/0x72dbaa8a09d71d09c6de0de439968e1e7c122020).

---

## Key info

| | |
|---|---|
| **Loss** | **~13.53 WETH** profit (`18366634484619156667 − 4837426434749649311 = 13529208039869487356` wei) |
| **Vulnerable contract** | `Vault4626` impl — [`0xD08579102fc28355C5839019b730Ce58F84E6a4d`](https://basescan.org/address/0xD08579102fc28355C5839019b730Ce58F84E6a4d#code) |
| **Vault proxy** | [`0x72dbAA8A09d71D09c6De0de439968e1E7c122020`](https://basescan.org/address/0x72dbaa8a09d71d09c6de0de439968e1e7c122020) |
| **Asset / non-asset** | USDC (`0x8335…2913`) / WETH (`0x4200…0006`) |
| **Attacker** | [`0xA27eAE743Cd8C03E9b7c25ebF43DADbBC6Df9bFA`](https://basescan.org/address/0xA27eAE743Cd8C03E9b7c25ebF43DADbBC6Df9bFA) |
| **Attack tx** | [`0x2f2e12fbdf541c28f3667153e5338f73a313096338dc5ca592453566debcd790`](https://basescan.org/tx/0x2f2e12fbdf541c28f3667153e5338f73a313096338dc5ca592453566debcd790) |
| **Chain / block** | Base / 47,958,574 / June 2026 |
| **Bug class** | `totalAssets()` quotes **donated idle non-asset WETH** into USDC value, while `redeem()` also **transfers that WETH** to the redeemer — double-counting donation as both share price and physical payout |

---

## TL;DR

1. `totalAssets()` ([Vault4626.sol:496-536](sources/Vault4626_D08579/src_Vault4626.sol#L496-L536)) returns idle USDC + LP value **plus** TWAP-quoted vault balances of the non-asset token (WETH):
   ```solidity
   vaultNonAssetQuoted = getQuoteAtTick(tick, vaultNonAsset, nonAssetToken, asset);
   return idle + assetInLP + quoted + vaultNonAssetQuoted;
   ```

2. `redeem()` ([Vault4626.sol:390-490](sources/Vault4626_D08579/src_Vault4626.sol#L390-L490)) sizes the USDC payout from `convertToAssets(shares)` (which uses inflated `totalAssets()`), then **additionally** transfers a pro-rata share of the vault's WETH to the redeemer.

3. Attack: Morpho-flash USDC → deposit for almost all shares → Balancer-flash WETH and **donate** it to the vault → redeem inflated shares → receive both overpriced USDC **and** the donated WETH → swap surplus USDC to WETH → repay flash loans → keep ~13.53 WETH.

4. Reproduced: attacker WETH `4.837 → 18.367` ([output.txt](output.txt)); vault `totalAssets` drops sharply.

---

## Vulnerable code

```solidity
// totalAssets — quotes donated WETH into share price
uint256 vaultNonAsset = IERC20(nonAssetToken).balanceOf(address(this));
uint256 vaultNonAssetQuoted = vaultNonAsset > 0
    ? VaultMathLib.getQuoteAtTick(tick, vaultNonAsset, nonAssetToken, address(asset)) : 0;
return idle + assetInLP + quoted + vaultNonAssetQuoted;

// redeem — pays USDC from convertToAssets (uses totalAssets) AND transfers WETH
assets = convertToAssets(shares);           // inflated by donation
...
_safeTransfer(nonAssetToken, receiver, nonAssetToSend);  // also pays the WETH
```

---

## Attack flow

```mermaid
sequenceDiagram
  participant A as Attacker
  participant M as Morpho
  participant B as Balancer
  participant V as Vault4626
  A->>M: flashLoan USDC
  A->>B: flashLoan WETH
  A->>V: deposit(all USDC) → majority shares
  A->>V: transfer WETH (donation)
  Note over V: totalAssets inflated by TWAP(WETH)
  A->>V: redeem(shares) → USDC + WETH
  A->>A: swap surplus USDC→WETH, repay flashes
```

---

## Recommendation

1. Do **not** count unsolicited non-asset balances in `totalAssets()` unless they are already reserved for a specific LP/fee accounting bucket that is **not** also transferred on redeem.
2. Prefer: only count strategy-reported balances; ignore raw `balanceOf(vault)` for non-asset tokens that redeem will pay out.
3. Donation-attack hardening: track accounting balances (not raw ERC20 balances) for share price.

---

## Fix

**Cap redeem's WETH payout so USDC paid plus WETH value never exceeds the fair share.**
`redeem()` now snapshots the redeemer's fair pro-rata share value
(`shares * totalAssets() / totalSupply`) on entry, and before the WETH transfer it caps the
non-asset payout so that the USDC paid plus the WETH paid, valued at the vault's own pricing tick,
cannot exceed that snapshot. The tick logic of `totalAssets()` moves into a `_twapTick()` helper
that both use. No storage slot, constructor or function signature changes. This is the
"layer B" no-overpayment cap the protocol shipped in its post-incident implementation
[`0x4c5f165e…`](https://basescan.org/address/0x4c5f165ed769c67809831178bbc00b6580139ea9#code).

```diff
         // 1) Calculate expected USDC amount based on TWAP
         assets = convertToAssets(shares);
+        // [FLM fix 2026-06-29 / layer B] Snapshot the fair pro-rata share value (asset terms) at
+        // entry; the non-asset payout in step 6 is capped against it.
+        uint256 _fairShareValue = totalSupply > 0 ? (shares * totalAssets()) / totalSupply : 0;
 ...
         } else {
             nonAssetToSend = 0;
         }
+        // [FLM fix 2026-06-29 / layer B] No-overpayment invariant: cap the non-asset payout so
+        // (asset paid + non-asset value) never exceeds the fair pro-rata share value snapshotted
+        // at entry. The idle fallback above pays all available asset AND the LP/donated non-asset.
         if (nonAssetToSend > 0 && nonAssetToken != address(0)) {
+            nonAssetToSend = _capNonAssetPayout(nonAssetToken, nonAssetToSend, _fairShareValue, assets);
+        }
+        if (nonAssetToSend > 0 && nonAssetToken != address(0)) {
             _safeTransfer(nonAssetToken, receiver, nonAssetToSend);
             emit WithdrawNonAsset(receiver, nonAssetToken, nonAssetToSend);
         }
```

```diff
     function totalAssets() public view returns (uint256) {
 ...
-        // _consultTwap(0) would divide-by-zero, so read slot0 spot tick directly.
-        int24 tick;
-        if (twapWindowSeconds > 0) {
-            tick = _consultTwap(twapWindowSeconds);
-        } else {
-            (, int24 spotTick,,,,,) = IUniswapV3PoolMinimal(pool).slot0();
-            tick = spotTick;
-        }
+        // _consultTwap(0) would divide-by-zero, so _twapTick() reads slot0 spot tick directly.
+        int24 tick = _twapTick();
 ...
+    /// @notice The tick used for share pricing: TWAP when twapWindowSeconds > 0, else slot0 spot.
+    ///         Shared by totalAssets() and the redeem no-overpayment cap (layer B).
+    function _twapTick() internal view returns (int24 tick) {
+        if (twapWindowSeconds > 0) {
+            tick = _consultTwap(twapWindowSeconds);
+        } else {
+            (, tick,,,,,) = IUniswapV3PoolMinimal(pool).slot0();
+        }
+    }
+
+    /// @notice [FLM fix 2026-06-29 / layer B] Cap a redeem's non-asset payout so that
+    ///         (assetsPaid + value(nonAsset at the pricing tick)) never exceeds fairShareValue.
+    function _capNonAssetPayout(address naToken, uint256 nonAssetAmount, uint256 fairShareValue, uint256 assetsPaid)
+        internal
+        view
+        returns (uint256)
+    {
+        uint256 naValue = VaultMathLib.getQuoteAtTick(_twapTick(), nonAssetAmount, naToken, address(asset));
+        uint256 allowed = fairShareValue > assetsPaid ? fairShareValue - assetsPaid : 0;
+        if (naValue > allowed) {
+            return naValue > 0 ? (nonAssetAmount * allowed) / naValue : 0;
+        }
+        return nonAssetAmount;
+    }
```

**Why it stops the exploit.** After the deposit and the 12.92 WETH donation, `convertToAssets()`
of the attacker's shares exceeds the vault's USDC, so `redeem()` falls back to paying all
1,771,858.838210 USDC it holds and then, on top, the LP WETH plus the donated WETH: 15.825 WETH
(25,007.41 USDC at the vault's tick) on the original code. The USDC alone already uses up most
of the attacker's fair share, so the cap cuts the WETH payout to 2.1037 WETH. The attacker
swaps its 16,840.11 USDC surplus to 10.62 WETH, holds about 12.73 WETH, and cannot repay the
12.92 WETH Balancer flash loan: the WETH transfer to Balancer reverts and takes the whole
transaction with it. The vault keeps all its tokens (`totalAssets()` stays at 21,945.064274 USDC
instead of dropping to 523.162713) and the attacker gains nothing. Funded with its own money
instead of flash loans, the same deposit, donate and redeem round trip gains 21,430.77 USDC of
value on the original code and loses 252.35 USDC on the patched one: the donation now stays
with the other holders.

**Provenance.** Protocol fix. 10,759 blocks (about six hours) after the attack (block 47,969,333, tx
[`0x10047610…`](https://basescan.org/tx/0x1004761e3041117956db4df818557fc6eb0112abe50bef37206cff3181fe829d))
the vault proxy was upgraded to implementation
[`0x4c5f165e…`](https://basescan.org/address/0x4c5f165ed769c67809831178bbc00b6580139ea9#code),
whose source marks its changes `[FLM fix 2026-06-29]`: layer A, a same-block deposit-then-redeem
guard (a new `_lastDepositBlock` mapping), and layer B, the no-overpayment cap. The patch takes
layer B, which the fix's own comments call the structural fix, since a same-block guard alone does
not stop the attack spread over two blocks. The snapshot line, `_twapTick()` and the
`totalAssets()` change are taken verbatim; the cap arithmetic is the same as the shipped
`VaultMathLib.capNonAssetPayout`, written as an internal function because the library linked to
the vulnerable implementation has no such function (the shipped fix deployed a new library to stay
under the 24,576-byte contract size limit; the patched runtime here is 24,505 bytes). Layer A and
the fix's unrelated hunks (an initializer lock on the implementation, a minimum TWAP window) are
left out. The protocol did not follow the Recommendation above: `totalAssets()` still counts the
vault's raw WETH balance, and the cap on what `redeem()` pays out is what removes the double
payment. The Key info's wei profit has an arithmetic slip: 18,366,634,484,619,156,667 −
4,837,426,434,749,649,311 = 13,529,208,049,869,507,356 wei, which is what the run shows.

**Verified with Foundry.** [patch/build-runtime.py](patch/build-runtime.py) fetches the
implementation's verified compiler input, checks that it recompiles to the deployed runtime byte
for byte, compiles the patched
[patch/src/src/Vault4626.sol](patch/src/src/Vault4626.sol) with the same settings and writes
[patch/runtime/0xd08579102fc28355c5839019b730ce58f84e6a4d.hex](patch/runtime/0xd08579102fc28355c5839019b730ce58f84e6a4d.hex),
which [test/Vault4626_patch.sol](test/Vault4626_patch.sol) etches over the implementation before
running the same attack contract at the same block:

```bash
ETHERSCAN_API_KEY=... python3 patch/build-runtime.py
_shared/run_poc.sh 2026-06-Vault4626_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_donationRedeemDrainsVault` (control, original code) | PASS: attacker gains 13.529208049869507356 WETH; vault `totalAssets()` 21,945.06 → 523.16 USDC |
| `test_vulnerable_selfFundedDonationGains` (control, original code) | PASS: deposit 1,755,018.73 USDC, donate 12.92 WETH, redeem → 1,771,858.84 USDC + 15.825 WETH, a gain of 21,430.77 USDC of value |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts at the Balancer repayment; attacker WETH, vault USDC, WETH, `totalAssets()` (21,945.064274 USDC) and share supply all unchanged |
| `test_patched_selfFundedDonationNoGain` (same round trip, patched code) | PASS: 1,771,858.84 USDC + 2.1037 WETH back, a loss of 252.35 USDC of value |
| `test_patched_honestRedeemPaysSameAsOriginal` (functionality) | PASS: a 1,000,000 USDC deposit redeems to 999,999.999999 USDC, the same as on the original code |
| `test_patched_proRataRedeemAfterPauseNotCapped` (functionality) | PASS: after the admin's `pause()` unwinds the LP, a 1,000,000 USDC depositor redeems 995,210.42 USDC + 3.036272711369677166 WETH through the capped branch, exactly what the original pays (~1,000,008 USDC of value) |
| `test_patched_smallDepositRedeem` (functionality) | PASS: 1,000 USDC in, 999.999999 USDC out, shares burned |

The EVM Playground above has no **Patched** mode for this hack: the vulnerable implementation's
verified source is not in the Playground's data (its bytecode could not be matched when the page
was built), so there is no source view to mark the fix in.

---

## References

- Attack tx: https://basescan.org/tx/0x2f2e12fbdf541c28f3667153e5338f73a313096338dc5ca592453566debcd790
- Analysis: https://x.com/DefimonAlerts/status/2071495744071086510
