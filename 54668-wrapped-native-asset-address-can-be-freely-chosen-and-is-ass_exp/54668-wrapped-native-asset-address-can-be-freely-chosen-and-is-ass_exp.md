# Sablier — a caller-chosen wrapped native drains tokens already in the proxy

> **Vulnerability classes:** vuln/input-validation/missing · vuln/logic/wrong-condition · vuln/dependency/unsafe-external-call

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Sablier V2 (SablierV2ProxyTarget) |
| **Finding** | Cantina / Zach Obront, AuditVault 54668 |
| **Vulnerable code** | `wrapAndCreateWithDurations` — `deposit{value: msg.value}()` on `createParams.asset` |
| **Harm** | 8 tokens that were already in the proxy are sent to the caller. The chosen wrapper mints 0. |
| **Chain** | local synthetic |

## TL;DR

`wrapAndCreateWithDurations` overwrites `totalAmount` with `msg.value` and wraps ETH by calling `deposit` on the asset address the caller supplies. It never checks how many tokens that call actually credited. A wrapper that mints nothing still lets the lockup pull `msg.value` of that token from the proxy. The proxy's existing 8 tokens are sent to the caller, and the 8 ETH is swept back to them. The same call against real WETH mints 8 WETH and leaves the pre-existing 8 WETH in the proxy.

## The vulnerable code

```solidity
function wrapAndCreateWithDurations(address lockupLinear, CreateWithDurations memory createParams)
    external
    payable
    returns (uint256 streamId)
{
    createParams.totalAmount = uint128(msg.value);
    // Wrap the native asset payment in ERC-20 form.
    // @> VULN: caller-chosen wrapped native; the tokens actually credited are never checked against msg.value.
    IWrappedNativeAsset(createParams.asset).deposit{value: msg.value}();
    _approve(lockupLinear, createParams.asset, createParams.totalAmount);
    streamId = lockupLinear.createWithDurations(createParams);
}
```

The published fix measures the token balance before and after `deposit` and reverts unless the credit equals `msg.value` (`_safeWrap`).

## Root cause

The asset is an argument, not a pinned WETH. `totalAmount` is taken from `msg.value` rather than from the change in `balanceOf`. `createWithDurations` then `transferFrom`s that amount out of the proxy. Any shortfall versus the tokens `deposit` minted is taken from the balance the proxy already held.

## Preconditions

The proxy already holds 8 tokens of an ERC-20 that implements `deposit()` but mints nothing. The caller is an envoy allowed to `execute` the target. They send 8 ETH with the call. No other privilege is required.

## Attack walkthrough

1. The proxy's balance of the chosen token is 0, then the victim's 8 tokens are transferred in.
2. The caller sets the wrapper's sweeper to themselves and delegatecalls `wrapAndCreateWithDurations` with that token as `asset` and `msg.value` of 8 ETH.
3. `totalAmount` becomes 8 ETH. `deposit` runs on the chosen wrapper, records a credit of 0, and returns the 8 ETH to the caller.
4. The lockup pulls 8 tokens from the proxy and sends them to the caller. The proxy ends at 0.

The control uses the same `wrapAndCreateWithDurations` with real WETH. `deposit` mints 8 WETH to the proxy, the lockup pulls those 8, and the 8 that were already there stay.

## Diagrams

```mermaid
flowchart TD
    A["Proxy already holds 8 tokens"] --> B["Caller sets asset to a wrapper that mints 0"]
    B --> C["totalAmount is overwritten with msg.value"]
    C --> D["VULN: deposit on the chosen wrapper credits 0"]
    D --> E["Lockup pulls 8 tokens from the proxy to the caller"]
    E --> F["Real WETH mints 1:1 and the existing 8 stay"]
```

## Impact

The caller receives 8 tokens that belonged in the proxy and gets their 8 ETH back. The proxy's balance of that token falls from 8 to 0. With real WETH the pre-existing balance is unchanged.

## Remediation

Pin the wrapped native, or reject the call unless the token balance increased by `msg.value` before approving the lockup and creating the stream.

## Fix

**Require the wrap to credit exactly `msg.value` tokens.** `wrapAndCreateWithDurations` now calls `_safeWrap`, which records the proxy's token balance, calls `deposit`, and reverts with `SablierV2ProxyTarget_CreditAmountMismatch` unless the increase equals `msg.value`. No state variable is added or reordered, and the external function signature is unchanged. This is the check Sablier shipped ([commit 3bbb0f1](https://github.com/sablier-labs/v2-periphery/commit/3bbb0f132e17e6c8c2d01d1e4b2b5b17e8c9e32e)).

```diff
     error CallNotDelegateCall();
+    /// Thrown when the wrapper credits an amount other than `msg.value`.
+    error SablierV2ProxyTarget_CreditAmountMismatch(uint256 msgValue, uint256 creditAmount);

         createParams.totalAmount = uint128(msg.value);
-        // Wrap the native asset payment in ERC-20 form.
-        // @> VULN: caller-chosen wrapped native; the tokens actually credited are never checked against msg.value.
-        IWrappedNativeAsset(createParams.asset).deposit{value: msg.value}();
+        // Safely wrap the native asset payment in ERC-20 form.
+        _safeWrap(createParams.asset);

+    function _safeWrap(address asset) internal {
+        uint256 initialBalance = IERC20Mini(asset).balanceOf(address(this));
+        IWrappedNativeAsset(asset).deposit{value: msg.value}();
+        uint256 creditAmount = IERC20Mini(asset).balanceOf(address(this)) - initialBalance;
+        if (creditAmount != msg.value) {
+            revert SablierV2ProxyTarget_CreditAmountMismatch(msg.value, creditAmount);
+        }
+    }
```

**Why it stops the exploit.** The call still sets `totalAmount` to 8 ETH and still calls `deposit` on the caller-chosen wrapper. That `deposit` credits 0. `creditAmount` is 0 and `msg.value` is 8 ETH, so the equality check reverts. The revert unwinds the funding transfer: the caller's token balance stays 0, the proxy's stays 0, and `streams` stays 0. A 1:1 wrap still succeeds. Eight WETH already in the proxy stay there, the caller receives the 8 WETH just wrapped, and one stream is created.

**Provenance.** Cantina recommended an allow list or a pinned wrapped-native address. The shipped fix measures the token credit. [50b2f42](https://github.com/sablier-labs/v2-periphery/commit/50b2f42c06a555c90f31246843aeaeb414eecf90) added `_safeWrap` and reverted when `creditAmount < msg.value` (`SablierV2ProxyTarget_LowCreditAmountAfterWrap`). [3bbb0f1](https://github.com/sablier-labs/v2-periphery/commit/3bbb0f132e17e6c8c2d01d1e4b2b5b17e8c9e32e) the next day requires `creditAmount == msg.value` and renames the error to `SablierV2ProxyTarget_CreditAmountMismatch`. That equality check is what the published [`SablierV2ProxyTarget`](https://github.com/sablier-labs/v2-periphery/blob/1123aee8ac0c50e8359ae3fb4f9b327fd9eeeb9d/src/SablierV2ProxyTarget.sol) still has. The report names commit `b7c426`; that prefix does not resolve in `sablier-labs/v2-periphery`. This model has one wrap function and no `Errors` library, so the error is declared on `ProxyTarget` and the helper uses `IERC20Mini`.

**Verified with Foundry.** The patched copy is [patch/src/test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass.sol](patch/src/test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass.sol). [test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass_patch.sol](test/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass_patch.sol) runs the same `Exploit` against it. The original test file is the control.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_chosen_wrapper_sends_proxy_tokens_to_caller` (control, original code) | PASS: caller balance 8 tokens, proxy emptied, wrapper minted 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `SablierV2ProxyTarget_CreditAmountMismatch(8 ether, 0)`; caller and proxy balances stay 0, `streams` stays 0 |
| `test_patched_realWethWrapKeepsExistingBalance` (1:1 wrap) | PASS: pre-existing 8 WETH stay in the proxy, caller receives 8, one stream created |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed wrap. "Go to the fix" stops on the equality check that reverts with `SablierV2ProxyTarget_CreditAmountMismatch`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/54668-wrapped-native-asset-address-can-be-freely-chosen-and-is-ass.md
- Cantina report (Sablier, July 2023, Zach Obront): https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf
- Vulnerable function: `sablier-labs/v2-periphery` `src/SablierV2ProxyTarget.sol` `wrapAndCreateWithDurations` (pre-fix body quoted in the finding). The published tree's `_safeWrap` is the fix: https://github.com/sablier-labs/v2-periphery/blob/1123aee8ac0c50e8359ae3fb4f9b327fd9eeeb9d/src/SablierV2ProxyTarget.sol
