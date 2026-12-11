# Canto — native gas tokens stuck in `ASDRouter` on successful redemption

> **Vulnerability classes:** vuln/fee/missing-refund · vuln/bridge/stuck-asset · genome: frozen-funds · locked-funds · bridge-stuck-asset

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_exp.sol](test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.md -->
<!-- date: 2024-03 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/insurance` · genome: `frozen-funds` · `locked-funds` · `bridge-stuck-asset`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — excess `msg.value` permanently stuck on `ASDRouter` (no recovery path) |
| **Protocol** | [Canto asD / ASDRouter](https://code4rena.com/reports/2024-03-canto) |
| **Vulnerable code** | `ASDRouter._sendASD` — success path never refunds leftover native value |
| **Bug class** | Missing native refund / stuck ETH |
| **Finding** | Code4rena 2024-03-canto · H-01 · #32129 |
| **Report** | [code4rena.com/reports/2024-03-canto](https://code4rena.com/reports/2024-03-canto) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.md) |
| **Status** | Confirmed (Canto). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Successful `lzCompose` → `_sendASD` on same-chain delivery uses **0** of `msg.value`.
2. Error paths refund fully; success paths do not refund the remainder.
3. Protocol invariant: `ASDRouter` native balance should always be zero.
4. HARM in the PoC: 1 ETH stuck on the router after a successful on-Canto send.

---

## The vulnerable code

```solidity
if (_payload._dstLzEid == cantoLzEID) {
    // just transfer the ASD tokens to the destination receiver
    ASDOFT(_payload._cantoAsdAddress).transfer(_payload._dstReceiver, _amount); // @> VULN: 0 of msg.value used; remainder never refunded
} else {
    // … only _feeForSend of msg.value used on cross-chain success …
}
// missing: refund address(this).balance to _cantoRefundAddress
```

**Fix:** after success, refund remaining native balance to `_cantoRefundAddress`.

---

## Root cause

Refunds exist only on failure (`_refundToken`). Success paths assume callers send exact value, but the contract neither requires nor refunds overpayment — so leftover CANTO/ETH is trapped with no owner recovery.

---

## Preconditions

- A successful asD redemption/compose path runs with non-zero `msg.value` (same-chain) or `msg.value > _feeForSend` (cross-chain).

---

## Attack walkthrough

1. Compose path delivers ASD on Canto with `msg.value = 1 ETH`.
2. `_sendASD` transfers ASD; uses none of the attached value.
3. **HARM:** router balance is 1 ETH; refund address receives 0.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Caller
    participant Router as ASDRouter
    participant ASD as MockASD
    participant Receiver

    Caller->>Router: sendOnCanto{value: 1 ETH}
    Router->>ASD: transfer(receiver, amount)
    ASD-->>Receiver: amount ASD
    Note over Router: 1 ETH stuck #59; no refund to cantoRefundAddress
```

---

## Impact

Native gas tokens are irrecoverably stuck on `ASDRouter`, breaking the documented zero-balance invariant. Severity raised to High because there is no safe recovery path once success returns.

---

## Fix

**Refund the unused msg.value to the refund address after a successful send.** On success,
`_sendASD` now sends the native value it did not spend to `_cantoRefundAddress`: all of
`msg.value` when Canto is the destination, `msg.value - _feeForSend` after a cross-chain send.
The router keeps a zero native balance. Storage layout and the external interface are unchanged.
This is the fix Canto shipped
([Plex-Engineer/ASD-V2 PR #6, commit 8f6ca86](https://github.com/Plex-Engineer/ASD-V2/commit/8f6ca86d93d2d6b905fce3908adeff0cd6bf686e)).

```diff
         if (_payload._dstLzEid == cantoLzEID) {
             // just transfer the ASD tokens to the destination receiver
             // ...
-            // FIX: if (address(this).balance > 0) payable(_payload._cantoRefundAddress).transfer(address(this).balance);
-            MockASD(_payload._cantoAsdAddress).transfer(_payload._dstReceiver, _amount); // @> VULN: 0 of msg.value used; remainder never refunded
+            // no native value is used on this path
+            MockASD(_payload._cantoAsdAddress).transfer(_payload._dstReceiver, _amount);
+            // msg.value might have been sent, refund this since it is not needed
+            if (msg.value > 0) {
+                _refundNative(_guid, _payload._cantoRefundAddress, msg.value, "no msg.value needed: canto is destination chain"); // FIX
+            }
             emit ASDSent(_guid, _payload._dstReceiver, _payload._cantoAsdAddress, _amount, _payload._dstLzEid, false);
         } else {
             // cross-chain path (reduced): only feeForSend of msg.value is used
@@
             (bool successfulSend, ) = payable(_payload._cantoAsdAddress).call{value: _payload._feeForSend}("");
             require(successfulSend, "send fail");
+            // check to make sure all msg.value was used, refund if not
+            uint leftOverNativeFee = msg.value - _payload._feeForSend;
+            if (leftOverNativeFee > 0) {
+                _refundNative(_guid, _payload._cantoRefundAddress, leftOverNativeFee, "too much msg.value sent for lz fee"); // FIX
+            }
             emit ASDSent(_guid, _payload._dstReceiver, _payload._cantoAsdAddress, _amount, _payload._dstLzEid, true);
-            // same missing-refund issue on cross-chain success when msg.value > feeForSend
         }
     }
 
+    event TokenRefund(bytes32 guid, address token, address refundAddress, uint256 amount, uint256 nativeAmount, string reason);
+
+    /// @dev Native-token part of the protocol's _refundToken: send the unused value to the refund address.
+    function _refundNative(bytes32 _guid, address _refundAddress, uint _nativeAmount, string memory _reason) internal {
+        emit TokenRefund(_guid, address(0), _refundAddress, 0, _nativeAmount, _reason);
+        (bool sent, ) = payable(_refundAddress).call{value: _nativeAmount}("");
+        require(sent, "native refund failed");
+    }
```

**Why it stops the exploit.** The PoC sends 1000 ASD to a receiver on Canto with 1 ETH attached.
On the original router that 1 ETH stays on the contract. With the fix the same branch passes the
whole 1 ETH to `_refundNative`, which sends it to the refund address, so the router's native
balance stays 0. The PoC's `require(address(router).balance == routerBefore + GAS, "native not stuck on router")`
then fails and the run reverts: nothing is stuck.

**Provenance.** Canto's fix calls its existing `_refundToken` with `address(0)` as the token and
a native amount, and changes `_refundToken` to skip the ERC-20 transfer for `address(0)`. The
reduction has no `_refundToken`, so the patch adds `_refundNative`, the native half of it (same
`TokenRefund` event, same low-level call). Where the real `_refundToken` wraps the value into
WCANTO when the call to the refund address fails, `_refundNative` reverts, because the reduction
has no WCANTO. The warden's recommendation (send `address(this).balance` with `transfer` at the
end of `_sendASD`) was not adopted by the protocol and is not used here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.sol](patch/src/test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.sol);
[test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_patch.sol](test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1 ETH stuck on the router, 1000 ASD delivered, refund address receives 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `native not stuck on router`; router holds 0 ETH, the caller keeps its 1 ETH |
| `test_patched_sameChainSendRefundsMsgValue` (functionality) | PASS: 1000 ASD delivered, refund address receives 1 ETH, router balance 0; a send with no value refunds nothing |
| `test_patched_crossChainSendRefundsExcessFee` (functionality) | PASS: 0.3 ETH fee paid, 0.7 ETH refunded, router balance 0; an exact fee refunds nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the line in `_sendASD` that hands
the 1 ETH to `_refundNative`.

---

## How to reproduce

```bash
cd evm-hack-registry/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_exp
forge test -vvv
```

---

## Sources

- [AuditVault finding #32129](https://github.com/Auditware/AuditVault/blob/main/findings/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.md)
- [Code4rena report 2024-03-canto](https://code4rena.com/reports/2024-03-canto)
- Reduced from [code-423n4/2024-03-canto@15160280](https://github.com/code-423n4/2024-03-canto/blob/1516028017a34ccfb4b0b19f5c5f17f5fa4cad42/contracts/asd/asdRouter.sol) `_sendASD`
