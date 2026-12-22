# YuzuUSD: Redeem fee left in poolSize inflates share price

> **Vulnerability classes:** vuln/unfair-mint · vuln/reward-accounting · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco.md -->

## Root cause

poolSize -= assets subtracts only the net payout, leaving the redeem fee in the pool; the escaped fee inflates the share price for remaining holders instead of going to the fee treasury — value silently redistributed rather than collected.

```solidity
    // ── verbatim YuzuILP._withdraw (the bug) followed by the flattened
    //    YuzuIssuer._withdraw body (burn shares, pay out the net `assets`). ──
    function _withdraw(address, address receiver, address owner, uint256 assets, uint256 shares) internal {
        poolSize -= assets; // @> BUG: only the NET payout leaves poolSize; the redeem fee stays in the pool and inflates share price for remaining holders
        // super._withdraw: burn the FULL share amount, transfer the NET assets out
        balanceOf[owner] -= shares;
```

## Why it's exploitable here

YuzuILP._withdraw subtracts only the net payout (gross minus redeem fee) from poolSize, so the fee stays in the pool and inflates share price for remaining holders; the second of two identical 100-yzUSD redeemers recovers a ~8.26 yzUSD windfall and pays a ~0.83% effective fee vs the first's ~9.09%, so ~8.26 yzUSD of redeem fees escape the protocol instead of being collected.

## Attack path

```mermaid
flowchart TD
  S0["Math helper returns result"]
  S1["Rounding direction helper"]
  S2["Share decimals offset"]
  S3["Compute redeem fee"]
  S4["Deposit entry point"]
  H["poolSize -= assets subtracts only the net payout, leaving the redeem f"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L54** — Math helper returns result: Setup: internal math library helper returning a computed value.
2. **L57** — Rounding direction helper: Setup: helper deciding whether a rounding mode rounds up.
3. **L128** — Share decimals offset: Setup: returns the vault's share/asset decimals offset used in conversions.
4. **L157** — Compute redeem fee: Computes the redeem fee taken out of a redemption amount.
5. **L169** — Deposit entry point: Setup: standard deposit function minting shares against incoming assets.
6. **L193** — Withdraw path (net payout): The withdraw core, where `assets` is the net payout after the redeem fee has already been deducted.
7. **L194** — Fee left in pool, not collected: Root cause: subtracts only the net payout from `poolSize`, so the redeem fee stays in the pool, inflating share price for holders instead of reaching the treasury.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **YuzuILP._withdraw subtracts only the net payout (gross minus redeem fee) from poolSize, so the fee stays in the pool and inflates share price for remaining holders; the second of two identical 100-yzUSD redeemers recovers a ~8.26 yzUSD windfall and pays a ~0.83% effective fee vs the first's ~9.09%, so ~8.26 yzUSD of redeem fees escape the protocol instead of being collected.**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Remove the redeem fee from poolSize and send it to a fee receiver.** `redeem` now gets both the
net payout and the fee from `_previewRedeem` and passes the fee to `_withdraw`, which subtracts
`assets + fee` from `poolSize` and transfers the fee to a new `feeReceiver`. `feeReceiver` is
appended after `poolSize`; the existing storage, the share/fee formulas and the external interface
(`deposit`, `redeem`, `previewRedeem`) are unchanged. This is the accounting YuzuUSD shipped for
this finding
([ouroboros-contracts a6f6318, "fix: [H-03]"](https://github.com/Telos-Consilium/ouroboros-contracts/commit/a6f63184389462d4e1a67efc2a31887fe944087a)).

```diff
     uint256 public poolSize; // YuzuILP.poolSize
+    address public feeReceiver; // FIX: YuzuProto.feeReceiver, where redeem fees are sent
 
     constructor(MiniToken _asset, uint256 _redeemFeePpm) {
         assetToken = _asset;
         redeemFeePpm = _redeemFeePpm;
+        feeReceiver = msg.sender; // FIX: the deployer stands in for the admin that sets feeReceiver
     }
 ...
-    // ── verbatim YuzuILP.previewRedeem ──
-    function previewRedeem(uint256 shares) public view returns (uint256) {
+    // ── YuzuProto._previewRedeem after the H-03 fix: the net payout AND the fee ──
+    function _previewRedeem(uint256 shares) internal view returns (uint256, uint256) {
         uint256 assets = _convertToAssetsWithdrawn(shares, Math.Rounding.Floor);
         uint256 fee = _feeOnTotal(assets, redeemFeePpm);
-        return assets - fee;
+        return (assets - fee, fee);
     }
 
+    function previewRedeem(uint256 shares) public view returns (uint256) {
+        (uint256 assets,) = _previewRedeem(shares);
+        return assets;
+    }
 ...
     function redeem(uint256 shares, address receiver, address owner) public returns (uint256) {
-        uint256 assets = previewRedeem(shares);
-        _withdraw(msg.sender, receiver, owner, assets, shares);
+        (uint256 assets, uint256 fee) = _previewRedeem(shares);
+        _withdraw(msg.sender, receiver, owner, assets, shares, fee);
         return assets;
     }
 ...
-    function _withdraw(address, address receiver, address owner, uint256 assets, uint256 shares) internal {
-        poolSize -= assets; // @> BUG: only the NET payout leaves poolSize; the redeem fee stays in the pool and inflates share price for remaining holders
+    function _withdraw(address, address receiver, address owner, uint256 assets, uint256 shares, uint256 fee) internal {
+        poolSize -= assets + fee; // FIX: the gross (net payout + fee) leaves poolSize; the fee no longer backs other holders' shares
         // super._withdraw: burn the FULL share amount, transfer the NET assets out
         balanceOf[owner] -= shares;
         totalSupply -= shares;
         assetToken.transfer(receiver, assets);
+        if (fee > 0) assetToken.transfer(feeReceiver, fee); // FIX: the fee is collected by feeReceiver
     }
```

**Why it stops the exploit.** Users A and B each deposit 100 yzUSD (200 yzUSD pool) and redeem in
turn at the 10% fee. On the original code A's redeem removed only the 90.909 net from `poolSize`,
leaving 109.091 yzUSD behind B's shares, so B received 99.174 and 8.264 yzUSD of fees escaped. With
the fix A's redeem removes the full 100 yzUSD (90.909 to A, 9.091 to `feeReceiver`), B's shares are
worth the remaining 100 and B also receives 90.909. The run's check that B out-earns A
(`require(buggyNetB > buggyNetA)`) reverts with `no fee avoidance`, the whole run is rolled back and
no escaped fee is marked at the sink. Replaying the same deposits and redeems on the patched vault,
`feeReceiver` collects both fees, 18.182 yzUSD, and nothing is left stranded in the vault.

**Provenance.** YuzuUSD's H-03 commit adds `feeReceiver` to `YuzuProto`, makes `_previewRedeem`
return `(assets - fee, fee)`, passes the fee into `_withdraw` and transfers it to `feeReceiver`
there, and in `YuzuILP` subtracts `_discountYield(assets + fee)` from `poolSize` when a redeem order
is filled. By then the shipped `YuzuILP` had already disabled its synchronous `_withdraw` (commit
f51dbc0, "fix: [L-12]"), so the patch applies the H-03 accounting to the synchronous path this PoC
reproduces; the yield rate is 0 here, so `_discountYield(assets + fee)` is `assets + fee`. The
synthetic vault has no admin role, so `feeReceiver` is set to the deployer in the constructor in
place of the initializer argument the real contract takes. This follows the audit's recommendation
to move collected fees out of the pool's accounting.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco.sol](patch/src/test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco.sol);
[test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco_patch.sol](test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeemFeeLeftInPool_enablesFeeAvoidance` (control, original code) | PASS: A gets 90.909, B gets 99.174 yzUSD; 8.264 yzUSD of fees escape |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no fee avoidance`; 0 marked at the sink; replayed, A and B both get 90.909 and `feeReceiver` holds 18.182 yzUSD |
| `test_patched_redeemCollectsFeeAndKeepsSharePrice` (functionality) | PASS: a redeem pays 90.909 net and 9.091 to `feeReceiver`; the remaining holder's `previewRedeem` and a new depositor's shares are unchanged; with a zero fee the payout is the full 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on `poolSize -= assets + fee` in A's redeem.
