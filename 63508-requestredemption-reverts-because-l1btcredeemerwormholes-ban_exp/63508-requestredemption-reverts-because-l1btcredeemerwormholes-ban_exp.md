# Threshold: Every Wormhole tBTC redemption reverts because the redeemer's satoshi balance is never cre

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban.md -->

## Root cause

Every Wormhole tBTC redemption reverts because the redeemer's satoshi balance is never credited in the Bank, so Bridge.requestRedemption's bank.transferBalanceFrom reverts ("Transfer amount exceeds balance") — bridged tBTC is permanently stranded (redemption-path DoS).

```solidity
    ) internal returns (uint256 redemptionKey, uint256 tbtcAmount) {
        // This contract (as balanceOwner) approves the Bridge to spend its Bank balance.
        // The amount for Bank allowance is in satoshi units (which is what `amount` already is).
        bank.increaseBalanceAllowance(address(thresholdBridge), amount); // @> grants the Bridge an allowance but NEVER credits this contract's Bank balance (the `tbtcVault.unmint` credit is missing) — Bridge.transferBalanceFrom later reverts

        // This contract calls the Bridge. The Bridge will see `msg.sender` (this contract) as the `balanceOwner`.
```

## Why it's exploitable here

Every Wormhole tBTC redemption reverts because the redeemer's satoshi balance is never credited in the Bank, so Bridge.requestRedemption's bank.transferBalanceFrom reverts ("Transfer amount exceeds balance") — bridged tBTC is permanently stranded (redemption-path DoS).

## Attack path

```mermaid
flowchart TD
  S0["Complete Wormhole transfer payload"]
  S1["Redemption amount in satoshis"]
  S2["Declare main UTXO argument"]
  S3["Grants allowance, never credits balance"]
  S4["Call requestRedemption on bridge"]
  H["Every Wormhole tBTC redemption reverts because the redeemer's satoshi "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xcc0e8eedd7…`:

1. **L371** — Complete Wormhole transfer payload: Setup: `completeTransferWithPayload` finalizes the inbound Wormhole tBTC transfer and returns the encoded redemption payload.
2. **L389** — Redemption amount in satoshis: Setup: supplies `amountInSatoshis`, the bridged tBTC amount in satoshi units that the redemption is meant to move.
3. **L397** — Declare main UTXO argument: Setup: declares the `mainUtxo` parameter the wallet uses to fund this Bitcoin redemption request.
4. **L403** — Grants allowance, never credits balance: Root cause: only calls `increaseBalanceAllowance` for the bridge but never credits the redeemer's Bank satoshi balance, leaving it at zero.
5. **L406** — Call requestRedemption on bridge: Invokes `requestRedemption`, whose internal `transferBalanceFrom` reverts 'Transfer amount exceeds balance' because the balance was never credited.
6. **L418** — Read back redemption request: Would fetch the stored `RedemptionRequest`, but this line is never reached since `requestRedemption` already reverted.
7. **L428** — Redemption amount field: Setup: `redemptionAmountSat` is the request struct's satoshi amount, part of the record the reverting call never gets to create.

## Fix

**Unmint the bridged tBTC to credit the redeemer's Bank balance before requesting the redemption.**
`_requestRedemption` now approves the `TBTCVault` for the tBTC that just arrived over Wormhole
and calls `tbtcVault.unmint(amount)`. That burns the tokens and credits the redeemer's satoshi
balance in the `Bank`. Only then does it convert the amount to satoshis, grant the Bridge a Bank
allowance and call `requestRedemption`. The 1e18 -> 1e8 conversion moves from
`requestRedemption` into `_requestRedemption`, and `amount` widens from `uint64` to `uint256`.
No state variables, constructor or external functions change. This is the fix Threshold shipped
([tbtc-v2 commit 57a61c3](https://github.com/threshold-network/tbtc-v2/commit/57a61c369adf58dcbe28b118b2a74c28c55ab735),
"refactor: add tbtc vault approve and unmint in redeemer contract").

```diff
         bytes memory redemptionOutputScript = wormholeTokenBridge
             .parseTransferWithPayload(encoded)
             .payload;
-
-        // Convert the received ERC20 amount (1e18) to satoshi equivalent (1e8) for Bridge operations.
-        uint64 amountInSatoshis = uint64(amount / SATOSHI_MULTIPLIER);
 
         (uint256 redemptionKey, ) = _requestRedemption(
             walletPubKeyHash,
             mainUtxo,
             redemptionOutputScript,
-            amountInSatoshis
+            amount
         );
 
         redemptionKey; // silence unused warning (event elided)
...
         bytes20 walletPubKeyHash,
         BitcoinTx.UTXO memory mainUtxo,
         bytes memory redemptionOutputScript,
-        uint64 amount
+        uint256 amount
     ) internal returns (uint256 redemptionKey, uint256 tbtcAmount) {
+        // Approve the TBTC vault to pull tBTC tokens from this contract to proceed
+        // with unminting.
+        tbtcToken.approve(address(tbtcVault), amount);
+        // Unmint tBTC tokens. This burns the ERC-20 tokens and credits this
+        // contract's balance in the Bank with the corresponding value in satoshis.
+        tbtcVault.unmint(amount); // FIX: the Bank balance is credited before the Bridge pulls it
+
+        // Convert the tBTC token amount (1e18 precision) to satoshis
+        // (1e8 precision) for Bridge operations.
+        uint64 amountInSatoshis = uint64(amount / SATOSHI_MULTIPLIER);
+
         // This contract (as balanceOwner) approves the Bridge to spend its Bank balance.
         // The amount for Bank allowance is in satoshi units (which is what `amount` already is).
-        bank.increaseBalanceAllowance(address(thresholdBridge), amount); // @> grants the Bridge an allowance but NEVER credits this contract's Bank balance (the `tbtcVault.unmint` credit is missing) — Bridge.transferBalanceFrom later reverts
+        bank.increaseBalanceAllowance(
+            address(thresholdBridge),
+            amountInSatoshis
+        );
 
         // This contract calls the Bridge. The Bridge will see `msg.sender` (this contract) as the `balanceOwner`.
         thresholdBridge.requestRedemption(
             walletPubKeyHash,
             mainUtxo,
             redemptionOutputScript,
-            amount
+            amountInSatoshis
         );
```

**Why it stops the exploit.** The DoS comes from the Bridge's `bank.transferBalanceFrom` finding
a zero Bank balance for the redeemer and reverting with "Transfer amount exceeds balance". With
the fix, `unmint` burns the 10 tBTC delivered by the Wormhole transfer and credits the redeemer
with 10e18 / 1e10 = 1e9 sat first, so the Bridge pulls that 1e9 sat, records the pending
redemption and the call completes. The PoC's `Exploit.run()` requires the redemption to revert;
on the patched code it does not, so `run()` reverts with "expected Wormhole redemption to revert
(DoS)" and no tBTC is recorded as stranded.

**Provenance.** MixBytes recommended increasing `L1BTCRedeemerWormhole`'s `Bank` balance before
calling `thresholdBridge.requestRedemption()`; the client had already fixed it in the commit
above. The patch applies that commit's `requestRedemption` and `_requestRedemption` changes
verbatim, plus a `// FIX:` comment on the `unmint` line. The commit also adds a `tbtcVault`
storage variable and initializer argument to the upgradeable contract; the PoC's flattened
contract already takes `tbtcVault` in its constructor, so that part is not needed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban.sol](patch/src/test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban.sol);
[test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban_patch.sol](test/63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redemptionRevertsBankBalanceNotCredited` (control, original code) | PASS: redemption reverts with "Transfer amount exceeds balance", redeemer's Bank balance 0, 10 tBTC stranded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "expected Wormhole redemption to revert (DoS)"; the same redemption completes, the Bridge holds 1e9 sat and the pending request is recorded |
| `test_patched_redemptionCreditsAndRequestsSatoshis` (functionality) | PASS: 1.23456789012 tBTC redeems as 123456789 sat, both allowances spent, no tBTC or Bank balance left; a second redemption to another wallet also works |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed redeemer. "Go to the fix" stops on the `tbtcVault.unmint` call that
credits the Bank balance before the Bridge pulls it.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63508-requestredemption-reverts-because-l1btcredeemerwormholes-ban_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Every Wormhole tBTC redemption reverts because the redeemer's satoshi balance is never credited in the Bank, so Bridge.requestRedemption's b**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
