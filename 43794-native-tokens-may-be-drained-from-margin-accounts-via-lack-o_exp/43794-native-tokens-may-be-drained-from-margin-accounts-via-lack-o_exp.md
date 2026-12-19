# Arkis: a margin command forwards its ETH value into an ERC-20 swap

> **Vulnerability classes:** `vuln/logic/missing-validation` · `vuln/defi/fee-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 ETH leaves the margin account and is swept from the router to the attacker |
| **Vulnerable contract** | `MarginAccount.execute` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | User command value is forwarded with no check that the call spends ETH |

## TL;DR

`execute` decodes the command list and writes the user command's `value` onto the last call. The payload is `swapExactTokensForTokens`, which is payable and does not refund `msg.value`. The margin account holds 10 ETH of leverage. The call sends all 10 ETH to the router and leaves it there. `swapExactETHForTokens` then sends the router's balance to the attacker. Forcing the ERC-20 call's value to 0 leaves the 10 ETH in the margin account.

## Background

Trail of Bits, Arkis DeFi Prime Brokerage review, December 2024, "Native tokens may be drained from margin accounts via lack of value validation." The quoted `CommandSafeExecutor.execute` assigns `_cmd.value` onto the last command and calls it. The report's second step is an ERC-20 swap whose value is the margin account's native balance. The third step, outside the account, sweeps the router.

## The vulnerable code

```solidity
Command[] memory cmdsToExecute = abi.decode(_encodedCmds, (Command[]));
uint256 n = cmdsToExecute.length;
// @> VULN: the user command's value is forwarded. An ERC-20 swap does not refund it.
cmdsToExecute[n - 1].value = _cmd.value;
// FIX: compliance must reject a non-zero value on a call that does not spend native ETH.
address target = cmdsToExecute[n - 1].target;
uint256 value = cmdsToExecute[n - 1].value;
bytes memory data = cmdsToExecute[n - 1].data;
(bool ok,) = target.call{value: value}(data);
```

The router:

```solidity
function swapExactTokensForTokens(uint256, uint256, address[] calldata, address, uint256)
    external
    payable
    returns (uint256[] memory amounts)
{
    amounts = new uint256[](2);
}
```

## Root cause

The value that travels with the call is taken from the user command. The executor does not ask whether that call's function spends ETH. A payable ERC-20 swap keeps whatever it is sent.

## Preconditions

- The margin account holds 10 ETH. In this run that balance is funded before `run()`.
- The router is an allowed target, matching the report's assumption that a Uniswap-like router is an authorized operator.
- `swapExactTokensForTokens` accepts ETH and does not refund it.
- A later call can send the router's ETH balance to an arbitrary recipient.

## Attack walkthrough

1. The margin account's balance is 10 ETH.
2. The command list's last value is 0. The outer command value is 10 ETH. `execute` overwrites the call value with 10 ETH.
3. The router receives 10 ETH and returns without moving it.
4. The margin account balance is 0. The router balance is 10 ETH.
5. `swapExactETHForTokens` sends that 10 ETH to `0x1111111111111111111111111111111111111111`.
6. The control writes 0 instead of the user value. The same payload leaves the 10 ETH in the margin account and the router at 0.

## Diagrams

```mermaid
flowchart TD
    A["Margin account holds 10 ETH of leverage"] --> B["User command value is the full balance"]
    B --> C["VULN execute copies that value onto the last call"]
    C --> D["swapExactTokensForTokens keeps the 10 ETH"]
    D --> E["Router balance is 10 ETH and the margin account is empty"]
    E --> F["swapExactETHForTokens sends the 10 ETH to the attacker"]
    C --> G["Control forces the ERC-20 call value to 0"]
    G --> H["Margin account still holds 10 ETH"]
```

## Impact

The attacker receives 10 ETH. The margin account and the router both end at 0. That 10 ETH was the account's native leverage balance, which the report describes as funds a user can exfiltrate through an authorized router. The control keeps all 10 ETH in the margin account.

## Remediation

Do not copy `_cmd.value` onto a call unless compliance has allowed that value for that target and selector. An ERC-20 swap should be called with value 0.

## Fix

**Reject a non-zero command value on a swap that does not spend ETH.** `execute` now asks whether the payload may carry native value before it copies `_cmd.value` onto the call. `swapExactTokensForTokens` spends no ETH, so a 10 ETH value reverts `MismatchedEthValue`. Storage layout and the external interface are unchanged. This is the rule Arkis shipped in PR #271: the command value is forwarded to compliance, and validators apply `refundEth` (`MismatchedEthValue` unless the value equals what the call spends).

```diff
     function execute(Command calldata _cmd, bytes memory _encodedCmds) external {
         Command[] memory cmdsToExecute = abi.decode(_encodedCmds, (Command[]));
         uint256 n = cmdsToExecute.length;
-        // @> VULN: the user command's value is forwarded. An ERC-20 swap does not refund it.
+        // FIX: Arkis PR #271. Compliance validates the command value. An ERC-20 swap
+        // does not spend native ETH, so a non-zero value is rejected (MismatchedEthValue).
+        require(_nativeValueAllowed(cmdsToExecute[n - 1].data, _cmd.value), "MismatchedEthValue");
         cmdsToExecute[n - 1].value = _cmd.value;
-        // FIX: compliance must reject a non-zero value on a call that does not spend native ETH.
         address target = cmdsToExecute[n - 1].target;
         uint256 value = cmdsToExecute[n - 1].value;
         bytes memory data = cmdsToExecute[n - 1].data;
@@
         require(ok, "call");
     }
 
+    /// @dev Same rule as AbstractValidator.refundEth: the value must equal what the
+    ///      call spends. This reduced router has no selector that spends the account's ETH.
+    function _nativeValueAllowed(bytes memory data, uint256 value) private pure returns (bool) {
+        if (data.length >= 4) {
+            bytes4 selector = bytes4(data);
+            // Token-for-token swaps spend no ETH, matching refundEth(0).
+            if (selector == Router.swapExactTokensForTokens.selector) return value == 0;
+        }
+        // This reduced router has no margin-account selector that spends ETH.
+        return value == 0;
+    }
+
     receive() external payable {}
```

**Why it stops the exploit.** The attack sets the outer command value to the margin account's 10 ETH and the payload to `swapExactTokensForTokens`. The new check sees that selector and a non-zero value, so `execute` reverts `MismatchedEthValue` before the router is called. The margin account keeps 10 ETH, the router stays at 0, and the attacker receives nothing.

**Provenance.** Trail of Bits TOB-ARK-10 recommended that compliance validate the transferred command value ([review](https://github.com/trailofbits/publications/blob/master/reviews/2024-12-arkis-defi-prime-brokerage-securityreview.pdf)). The report's Detailed Fix Review records the finding Resolved in PR #271: `CommandSafeExecutor` forwards `_cmd.value` to the compliance diamond, and validators refund native tokens unless the call explicitly needs them. The GitLab PR is not public; the live Account `0x8a6f1c00b2799e6e175b94865c68e3836683ff33` and `AbstractValidator.refundEth` on the compliance diamond show that shipped path. This PoC has no compliance diamond, so the same rule is applied inside `execute`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o.sol](patch/src/test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o.sol); [test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o_patch.sol](test/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_margin_eth_is_swept_from_the_router` (control, original code) | PASS: attacker gained 10 ETH, margin account empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MismatchedEthValue`; margin account keeps 10 ETH, attacker balance unchanged |
| `test_patched_erc20SwapWithZeroValueStillWorks` (honest ERC-20 swap) | PASS: `execute` with value 0 succeeds and the margin account still holds 10 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed margin account. "Go to the fix" stops on the value check that now reverts.

## How to reproduce

```bash
cd 43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o_exp
forge test -vv
```

`test_exploit_margin_eth_is_swept_from_the_router` deals 10 ETH to the margin account, then asserts the attacker gained 10 ETH. `test_control_zero_value_leaves_the_eth` asserts the margin account still holds 10 ETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43794-native-tokens-may-be-drained-from-margin-accounts-via-lack-o.md
- Trail of Bits review: https://github.com/trailofbits/publications/blob/master/reviews/2024-12-arkis-defi-prime-brokerage-securityreview.pdf
