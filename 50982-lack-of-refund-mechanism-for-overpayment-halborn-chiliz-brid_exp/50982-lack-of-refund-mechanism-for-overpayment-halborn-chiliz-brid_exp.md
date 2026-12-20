# Chiliz bridge: a 5 ether ERC20 deposit locks the 4 ether overpayment

> **Vulnerability classes:** vuln/bridge · vuln/logic

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC.
> PoC: [test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_exp.sol](test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 4 ether of native value stuck in the ERC20 handler |
| **Protocol** | Chiliz Bridge |
| **Bug class** | No refund of native overpayment on ERC20 deposit |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid.md) |
| **Report** | [Halborn, Chiliz Bridge Updates](https://www.halborn.com/audits/chiliz/bridge-updates-smart-contract-security-assessment) |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`Bridge.deposit` requires `msg.value >= fee` and then sends `msg.value - fee` to the resource handler. The ERC20 handler's `deposit` never refunds that native value. A depositor who sends 5 ether against a 1 ether fee locks 4 ether in the handler. The fixed bridge returns the 4 ether to the caller and keeps only the fee.

## The vulnerable code

```solidity
require(msg.value >= FEE, "invalid value");
uint256 valueToSend = msg.value - FEE;
if (valueToSend > 0) {
    // @> VULN: excess native value is forwarded and never refunded
    payable(address(handler)).transfer(valueToSend);
}
handler.deposit(resourceID, destinationChainID, 1, msg.sender, data);
```

## Root cause

The fee is `msg.value` minus a remainder, and the remainder is pushed to the handler with `transfer`. For an ERC20 resource the handler does not spend or return that ETH. Nothing in `deposit` sends the excess back to `msg.sender`. The user who overpays cannot recover it.

## Preconditions

- `deposit` is permissionless.
- The resource id maps to an ERC20 handler.
- Fee is 1 ether. The caller sends 5 ether. The note's own test uses value 500 against the same function.

## Attack walkthrough

1. Call deposit with 5 ether.
2. Pass the fee check because 5 >= 1.
3. Compute the excess as 4 ether.
4. Transfer the 4 ether to the ERC20 handler.
5. Handler.deposit returns without a refund.
6. Handler balance is 4 ether. Bridge balance is the 1 ether fee.

## Diagrams

```mermaid
flowchart TD
  A["User calls deposit with 5 ether"] --> B["Fee is 1 ether"]
  B --> C["VULN: transfer 4 ether to the ERC20 handler"]
  C --> D["Handler.deposit does not refund"]
  D --> E["4 ether stays stuck"]
```

## Impact

The depositor loses 4 ether. It sits on the ERC20 handler with no withdraw path in the quoted code. The control refunds the 4 ether and the handler balance stays 0; the only amount kept is the 1 ether fee.

## Remediation

Refund `msg.value - fee` to `msg.sender` (the fix the Chiliz team applied in the handler), or do not forward native value to an ERC20 handler.

## Fix

**Refund the ERC20 deposit's native overpayment to the depositor.** `Bridge.deposit` now
forwards `msg.value - FEE` as call value on `handler.deposit`, and `ERC20Handler.deposit`
refunds that `msg.value` to the depositer. Storage layout and the rest of the file stay
the same, including the original `BridgeFixed` control. This is the pair Chiliz shipped:
the handler refund in
[commit 369bb8ba](https://gitlab.mediarex.com/mediarex/blockchain/bridge-contracts/-/commit/369bb8ba9926ad704e8aebd2692f03d9f343021e),
and the live Bridge call
`depositHandler.deposit{value: msg.value - _fee}(...)`.

```diff
-    function deposit(bytes32, uint8, uint64, address, bytes calldata) external {
-        // ERC20 deposit does not refund the native value Bridge forwarded.
+    function deposit(bytes32, uint8, uint64, address depositer, bytes calldata) external payable {
+        // FIX: refund native value forwarded with the deposit (Chiliz ERC20Handler)
+        if (msg.value != 0) {
+            depositer.call{value: msg.value}("");
+        }
     }
```

```diff
         require(msg.value >= FEE, "invalid value"); // S:fee
         uint256 valueToSend = msg.value - FEE; // S:excess
-        if (valueToSend > 0) { // S:if
-            // @> VULN: excess native value is forwarded and never refunded
-            payable(address(handler)).transfer(valueToSend); // S:vuln
-        }
-        handler.deposit(resourceID, destinationChainID, 1, msg.sender, data); // S:dep
+        // FIX: forward the excess as call value; ERC20Handler.deposit refunds it
+        handler.deposit{value: valueToSend}(resourceID, destinationChainID, 1, msg.sender, data); // S:dep
```

**Why it stops the exploit.** The 5 ether deposit still pays the 1 ether fee. The remaining
4 ether is attached to `handler.deposit` instead of sitting on the handler after a bare
`transfer`. The handler sees `msg.value == 4 ether` and sends it back to the depositer, so
the handler balance is 0, `locked` is 0, and the marker mints 0. The caller holds the
refunded 4 ether; the bridge keeps only the fee.

**Provenance.** Halborn recommended refunding excess native value in `deposit`. The finding
records the Chiliz team as solving HAL-07 by adding a refund in the handler
([369bb8ba](https://gitlab.mediarex.com/mediarex/blockchain/bridge-contracts/-/commit/369bb8ba9926ad704e8aebd2692f03d9f343021e)).
The verified Ethereum `ERC20Handler` at `0x2F1d2754393356AEA6334180DA04BAB84412D580` makes
`deposit` payable and, when `msg.value != 0`, calls `depositer` with that value. The verified
Bridge at `0xc94c4Ec62a59fCF4964873cC6529559Cc7717388` forwards `msg.value - _fee` on that
call. The PoC's `BridgeFixed` refunds from the bridge and never sends ETH to the handler;
that control is left unchanged. The live handler does not check the refund call's success;
this patch keeps that form.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid.sol](patch/src/test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid.sol);
[test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_patch.sol](test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_fiveEtherDepositLocksFour` (control, original code) | PASS: 5 ether in, handler holds 4 ether, bridge holds the 1 ether fee |
| `test_patched_exploitBlocked` (same deposit, patched code) | PASS: handler balance 0, caller holds 4 ether, marker mints 0 |
| `test_patched_overpayRefundsExcess` (honest overpay) | PASS: caller pays only 1 ether, 4 ether returned, handler holds 0 |
| `test_patched_exactFeeStillDeposits` (exact fee) | PASS: 1 ether stays on the bridge, handler holds 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same 5 ether deposit against the fixed bridge and handler. "Go to the fix" stops on the
handler refund that returns the 4 ether excess.

## How to reproduce

```bash
cd 50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_exp
forge test -vv
```

`run()` is the harm path. The control test uses the corrected comparison or guard and does not produce the loss number.
