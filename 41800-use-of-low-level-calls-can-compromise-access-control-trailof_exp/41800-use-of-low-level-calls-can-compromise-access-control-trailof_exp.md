# Wonderland Prophet: the callback module spends another user's bond

> **Vulnerability classes:** `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41800-use-of-low-level-calls-can-compromise-access-control-trailof.md -->
<!-- date: 2024-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC of the victim's bond transferred to the attacker |
| **Vulnerable contract** | `CallbackModule.finalizeRequest` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Privileged module performs a user-chosen low-level call |

## TL;DR

`finalizeRequest` is `onlyOracle` and then executes `_params.target.call(_params.data)`. The module is the only address allowed to call `Accounting.pay`. A request whose callback target is Accounting and whose calldata is `pay(victim, attacker, 1000)` moves the victim's bond to the attacker when the oracle finalizes. A direct `pay` from the attacker reverts with `onlyAllowedModule`. A fixed callback that only pings a notifier leaves the bond in place.

## The vulnerable code

```solidity
function finalizeRequest(bytes calldata finalityModuleData) external onlyOracle {
    RequestParameters memory _params = decodeRequestData(finalityModuleData);
    _params.target.call(_params.data); // @> VULN
}
```

```solidity
function pay(address from, address to, uint256 amount) external {
    require(msg.sender == allowedModule, "onlyAllowedModule");
    bonded[from] -= amount;
    token.transfer(to, amount);
}
```

## Root cause

The callback target and calldata are chosen by the requester, but the call runs with the module's privilege. `onlyAllowedModule` checks `msg.sender`, which is the module, not the user who wrote the calldata.

## Preconditions

- Accounting records a bond for the victim and holds the tokens (1000 USDC).
- `allowedModule` is the callback module.
- The oracle finalizes a request whose `finalityModuleData` decodes to that target and calldata. The report's scenario is a protocol that lets the end user set the callback.

## Attack walkthrough

1. The attacker builds `pay(victim, attacker, 1000)` and wraps it as `(accounting, data)`.
2. The oracle calls `finalizeRequest`. `onlyOracle` passes.
3. `target.call(data)` enters `pay`. `msg.sender` is the module, so `onlyAllowedModule` passes.
4. The victim's bond goes to 0. The attacker holds 1000 USDC. Accounting's token balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["User sets callback target to Accounting and data to pay"] --> B["Oracle calls finalizeRequest"]
    B --> C["Module does target.call of the user calldata"]
    C --> D["pay sees the module as msg.sender and transfers the bond"]
    D --> E["Victim bond is 0 and the attacker holds 1000 USDC"]
```

## Impact

Any user bond the module is allowed to pay can be redirected. This run moves the full 1000 USDC bond. The same authority can reach other `onlyAllowedModule` functions; the report names dispute-status updates on the oracle as a second sink.

## Fix

**Pass user bytes to prophetCallback instead of executing them.** `finalizeRequest` still calls the requester's target, and its signature and storage layout are unchanged. The calldata is `prophetCallback(data)` rather than `data` itself. This is the call in the published `CallbackModule` ([Trail of Bits fix review](https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf), appendix G, TOB-WOND-11, resolved in PR 56; source in `@defi-wonderland/prophet-modules` `0.0.0-022dfec8`).

```diff
     function finalizeRequest(bytes calldata finalityModuleData) external onlyOracle {
         RequestParameters memory _params = decodeRequestData(finalityModuleData);
-        _params.target.call(_params.data); // @> VULN: user-chosen target and calldata run with module privileges
-        // FIX: call a fixed notifier interface; do not forward arbitrary calldata
+        // User bytes are the argument to prophetCallback, not the calldata.
+        _params.target.call(abi.encodeCall(IProphetCallback.prophetCallback, (_params.data)));
         emit Callback(_params.target, _params.data);
     }
```

```diff
+interface IProphetCallback {
+    function prophetCallback(bytes calldata _callData) external returns (bytes memory _callResponse);
+}
```

**Why it stops the exploit.** `run()` still asks the oracle to finalize a callback whose target is Accounting and whose bytes are `pay(victim, attacker, 1000 ether)`. The module now calls `prophetCallback` on Accounting. Accounting has no such function and no fallback, the inner call fails, and the return is ignored, so `bonded[victim]` stays `1000 ether` and Accounting still holds the `1000` USDC. `run()` then requires the attacker balance to be `1000 ether`, sees `0`, and reverts with `attacker received the bond`.

**Provenance.** The finding's short-term recommendation is to replace the arbitrary low-level callback with a specific callback interface. Appendix G records that Wonderland did that in PR 56. The prophet-modules repository is not public. The packages Trail of Bits reviewed (through `0.0.0-e18f972e`) use the high-level call `IProphetCallback(target).prophetCallback(data)`, which reverts when the target has no such function. From `0.0.0-b3fa5d2c` onward the published `finalizeRequest` keeps that selector and ignores a failed inner call. This patch copies that later line. No caller list was added.

**Verified with Foundry.** The patched copy is [patch/src/test/41800-use-of-low-level-calls-can-compromise-access-control-trailof.sol](patch/src/test/41800-use-of-low-level-calls-can-compromise-access-control-trailof.sol). [test/41800-use-of-low-level-calls-can-compromise-access-control-trailof_patch.sol](test/41800-use-of-low-level-calls-can-compromise-access-control-trailof_patch.sol) runs the same `Exploit` against it. The control is the original test.

```bash
cd 41800-use-of-low-level-calls-can-compromise-access-control-trailof_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_callback_pays_victim_bond_to_attacker` (control, original code) | PASS: attacker balance `1000 ether`, victim bond `0`, Accounting balance `0` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker received the bond`; attacker balance `0`, victim bond `1000 ether`, Accounting balance `1000 ether` |
| `test_patched_callbackDeliversDataAndKeepsBond` (honest callback) | PASS: a direct `pay` reverts with `onlyAllowedModule`; `prophetCallback` on an honest target receives the payload from the module; the bond stays `1000 ether` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the `prophetCallback` call.

## How to reproduce

```bash
cd 41800-use-of-low-level-calls-can-compromise-access-control-trailof_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41800-use-of-low-level-calls-can-compromise-access-control-trailof.md
- Report: https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf
- Blamed line: `CallbackModule.finalizeRequest` low-level call, figure 11.1 of that review
