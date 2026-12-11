# Level Money: USDT withdraw from AaveV3YieldManager reverts and leaves 1000 USDT stuck

> **Vulnerability classes:** `vuln/dependency/unsafe-external-call` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDT cannot leave AaveV3YieldManager |
| **Vulnerable contract** | `AaveV3YieldManager.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (any withdrawer) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `IERC20.transfer` expects a bool and USDT's `transfer` returns nothing |

## TL;DR

USDT is a configured asset of `AaveV3YieldManager`. `withdraw` calls `IERC20.transfer`, which ABI-decodes a bool. USDT's `transfer` returns no data, so the call reverts. The manager still holds 1000 USDT and the caller receives 0. Calling the same token's `transfer` directly, without the bool decode, pays the 1000 USDT out.

## Background

Cantina, Level Money, October 2024, Mario Poneder. The yield manager is meant to take USDC and USDT, supply them to Aave, and later return the underlying. The report names three raw ERC-20 calls, including `AaveV3YieldManager.sol` around the withdraw transfer. USDT is not fully ERC-20: `transfer` does not return a bool. Solidity still tries to decode one. The fix landed in PRs 25 and 26 and is to use SafeERC20.

## The vulnerable code

```solidity
uint256 bal = NonReturningUSDT(token).balanceOf(address(this));
require(bal >= amount, "bal");
IERC20(token).transfer(msg.sender, amount); // @> VULN: USDT.transfer returns no bool
```

```diff
- IERC20(token).transfer(msg.sender, amount);
+ IERC20(token).safeTransfer(msg.sender, amount);
```

`safeTransfer` accepts an empty return payload. A direct call on the concrete USDT-shaped token does the same, which is the control.

## Root cause

The high-level call through `IERC20` appends a decode of 32 bytes of returndata. USDT's `transfer` returns nothing, `returndatasize` is 0, and the decoder reverts. The tokens never move. The same pattern breaks `transferFrom` and `approve` wherever the code uses the raw interface on USDT.

## Preconditions

- USDT is the underlying. The manager's `underlyingToaToken` and `tokenToWrapper` entries are set, so this is not a missing-configuration revert.
- The manager already holds 1000 USDT (6 decimals, `1000e6`), which is the balance after a successful Aave unwind.
- The caller asks to withdraw that full balance.

## Attack walkthrough

1. The caller invokes `withdraw(USDT, 1000e6)`.
2. The aToken and wrapper lookups succeed.
3. `balanceOf` is 1000 USDT and the balance check passes.
4. `IERC20.transfer` reverts on the empty return.
5. The low-level call reports failure, so `run()` itself does not revert.
6. The manager still holds 1000 USDT. The caller holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Manager holds 1000 USDT"] --> B["withdraw loads the aToken and wrapper"]
    B --> C["Balance check passes"]
    C --> D["VULN IERC20.transfer expects a bool"]
    D --> E["USDT returns no data and the call reverts"]
    E --> F["1000 USDT stays in the manager"]
    C --> G["Control calls transfer directly and the caller receives 1000"]
```

## Impact

A user who supplied USDT cannot withdraw it. The 1000 USDT stays in the yield manager. Unwinding the Aave position by hand is the only recovery, which is the break in the intended flow the report describes. The control pays the same 1000 USDT to the caller and leaves the manager empty.

## Remediation

Use SafeERC20 for `transfer`, `transferFrom`, and `approve` on every token the yield manager and the reserve manager touch, including USDT.

## Fix

**Pay withdrawals out with SafeERC20.safeTransfer.** `withdraw` sends the underlying with
`IERC20(token).safeTransfer(msg.sender, amount)` instead of `IERC20(token).transfer(msg.sender, amount)`.
This is the fix Level shipped ([PR 26](https://github.com/Level-Money/contracts/pull/26), "Mitigation
Review Fix"). Nothing else in the manager changes: storage layout, interface, the lookups and the
balance check are as before.

```diff
         uint256 bal = NonReturningUSDT(token).balanceOf(address(this)); // S4
         require(bal >= amount, "bal"); // S5
-        IERC20(token).transfer(msg.sender, amount); // @> VULN: USDT.transfer returns no bool, so this ABI-decode reverts
+        IERC20(token).safeTransfer(msg.sender, amount); // FIX: SafeERC20 accepts USDT's empty return (Level PR 26)
         // FIX: SafeERC20.safeTransfer, which accepts an empty return
     }
+
+// FIX: OpenZeppelin's SafeERC20 (v5 semantics), which BaseYieldManager already imports with
+// `using SafeERC20 for IERC20`. Appended here so the lines above keep their numbers.
+using SafeERC20 for IERC20;
+
+library SafeERC20 {
+    error SafeERC20FailedOperation(address token);
+
+    function safeTransfer(IERC20 token, address to, uint256 value) internal {
+        (bool success, bytes memory returndata) = address(token).call(abi.encodeCall(token.transfer, (to, value)));
+        if (!success) {
+            assembly {
+                revert(add(returndata, 0x20), mload(returndata))
+            }
+        }
+        // An empty return is accepted (USDT); a returned value must decode to true.
+        if (returndata.length == 0 ? address(token).code.length == 0 : !abi.decode(returndata, (bool))) {
+            revert SafeERC20FailedOperation(address(token));
+        }
+    }
+}
```

**Why it stops the exploit.** The harm is the failed payout: the bool decode after USDT's `transfer`
reverts and 1000 USDT stay in the manager. `safeTransfer` makes a low-level call and decodes a
bool only when the token returns data, so USDT's empty return counts as success. In the same run
`withdraw(USDT, 1000e6)` now succeeds, the run's own check `require(!ok, "withdraw should revert")`
fails and the run reverts with `withdraw should revert`. The same call from the same withdrawer
then pays out 1000000000 (1000 USDT) and leaves the manager with 0.

**Provenance.** Level's PR 26 changed exactly this line in `AaveV3YieldManager.withdraw` from
`transfer` to `safeTransfer`; PR 25 ("Audit Fixes") had already moved the other raw calls to
SafeERC20. The real contract gets `safeTransfer` from OpenZeppelin's SafeERC20 through
`BaseYieldManager`'s `using SafeERC20 for IERC20`. The PoC file is self-contained with no imports,
so the patch appends a minimal `SafeERC20` with OpenZeppelin v5 behaviour (empty return accepted;
a `false` return or a token without code rejected) and a file-level `using` after the last
contract, which keeps every earlier line number.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non.sol](patch/src/test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non.sol);
[test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non_patch.sol](test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_usdt_withdraw_reverts_and_locks_1000` (control, original code) | PASS: withdraw reverts; manager keeps 1000 USDT, caller 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw should revert`; the same withdraw pays the caller 1000000000 and leaves the manager at 0 |
| `test_patched_withdrawPaysOutAndStillChecks` (functionality) | PASS: USDT withdrawals of 400 and 600 pay out; over-withdraw reverts with `bal`; a bool-returning token pays out; a token returning `false` reverts with `SafeERC20FailedOperation` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the `safeTransfer` payout in `withdraw`.

## How to reproduce

```bash
cd 46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non_exp
forge test -vv
```

`test_exploit_usdt_withdraw_reverts_and_locks_1000` asserts the manager still holds 1000 USDT and the caller holds 0. `test_control_direct_usdt_transfer_pays_the_caller` asserts the direct transfer delivers 1000 USDT. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_level_money_october_2024.pdf
