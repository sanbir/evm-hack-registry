# Nested Finance: a delegatecall to an empty account reports success and the position is liquidated

> **Vulnerability classes:** `vuln/dependency/unsafe-external-call`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.md -->
<!-- date: 2023-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 NEST seized. The top-up that would have saved the position did not run |
| **Vulnerable contract** | `NestedWallet.functionDelegateCallUnverified` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (liquidator) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2023-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Low-level delegatecall succeeds when the target has no code |

## TL;DR

`functionDelegateCallUnverified` delegatecalls a target and treats a `true` success flag as "the payload ran". The EVM returns success for an account with no code. Bob's `topUp(500)` against a codeless HyVM address reports success, collateral stays 1000, the position needed 1500, and liquidation transfers the 1000 NEST to the caller. The report reaches the empty account by destroying the HyVM. This reduction starts from that end state: `address(0xBEEF)` has no code, which is exactly the condition the missing `extcodesize` check fails to reject. Cancun `SELFDESTRUCT` no longer clears code across transactions, so the synthetic does not pretend a later selfdestruct deleted the runtime code.

## The vulnerable code

```solidity
(bool success, bytes memory returndata) = target.delegatecall(data); // @> VULN
if (success) {
    return returndata;
}
```

`executeChecked` adds `require(target.code.length > 0)` before the same delegatecall. Against a live HyVM, `topUp(500)` raises collateral from 1000 to 1500 and liquidation reverts. Against `address(0xBEEF)` the checked path reverts and the 1000 NEST stays in the wallet.

## Root cause

`CALL`, `DELEGATECALL`, and `STATICCALL` return success when the destination has no code. Nested's helper documents that it skips the existence check to save gas, on the assumption the target is always a contract. Trail of Bits notes that assumption is already broken by a separate issue that can destroy the HyVM.

## Preconditions

- The wallet holds a position token balance (1000 NEST) and collateral of 1000 against a required 1500.
- The execution target is an account with empty code.
- Liquidation is permissionless once collateral is short.

## Attack walkthrough

1. The wallet is told to delegatecall `topUp(500)` to `address(0xBEEF)`.
2. The delegatecall returns success and empty returndata. `credit` is never called. Collateral stays 1000.
3. `lastSuccess` is stored as true.
4. `liquidate` sees collateral under 1500 and transfers 1000 NEST to the caller.

## Diagrams

```mermaid
flowchart TD
    A["Wallet delegatecalls topUp on an account with no code"] --> B["EVM returns success and runs nothing"]
    B --> C["Collateral stays 1000 and the call is marked successful"]
    C --> D["Liquidation seizes 1000 NEST"]
```

## Impact

The user believes the save transaction worked. The position is liquidated and the 1000 NEST moves to the liquidator. With the codesize check, the same top-up either reverts (empty target) or actually credits collateral (live HyVM) and cannot be liquidated.

## Fix

**Verify the delegatecall result against the target instead of trusting the success flag.** The
wallet's `functionDelegateCallUnverified` becomes a verified `functionDelegateCall`: when the
delegatecall succeeds with empty returndata, it requires `target.code.length > 0`. Both callers
use the renamed helper. The storage layout and the external interface do not change. This follows
the change Nested made for this finding (PR #102, per Trail of Bits' fix review).

```diff
-    function functionDelegateCallUnverified(address target, bytes memory data) internal returns (bytes memory) {
-        (bool success, bytes memory returndata) = target.delegatecall(data); // @> VULN: no extcodesize check; a codeless account returns success and runs nothing
-        // FIX: require(target.code.length > 0, "no code");
+    function functionDelegateCall(address target, bytes memory data) internal returns (bytes memory) {
+        (bool success, bytes memory returndata) = target.delegatecall(data);
+        if (success && returndata.length == 0) require(target.code.length > 0, "Address: call to non-contract"); // FIX: verify the result against the target
         if (success) {
             return returndata;
         }
         _revert(returndata);
     }
 
     function execute(address target, bytes memory data) external {
-        functionDelegateCallUnverified(target, data);
+        functionDelegateCall(target, data);
         lastSuccess = true;
     }
```

(`executeChecked` gets the same one-word rename.)

**Why it stops the exploit.** The attack depends on `execute` returning normally after the
`topUp(500)` delegatecall to `address(0xBEEF)`, which ran no code. The delegatecall still reports
success with empty returndata, but the helper now sees that the target has no code and reverts
with `Address: call to non-contract`. `lastSuccess` is never set, collateral stays 1000, and
`run()` unwinds before `liquidate()`: the wallet keeps its 1000 NEST and the liquidator gets 0.
Calls to a live HyVM are unaffected: the top-up lands and collateral reaches 1500.

**Provenance.** Trail of Bits'
[fix review](https://github.com/trailofbits/publications/blob/master/reviews/2023-02-nestedfinance-smartcontracts-securityreview.pdf)
lists TOB-NESTED-2 as partially resolved in PR #102: Nested removed `functionDelegateCallUnverified`
and used `functionDelegateCall` for calls to the HyVM, while `Proxy.huff` kept its unchecked call.
The PR is in a private repository, so the check is written in the form of OpenZeppelin's
`verifyCallResultFromTarget`, the step the original helper's comment says it skipped (same
condition, same message). The report's short-term recommendation was an existence check before
every low-level call; the verified helper applies it where it matters, when a call succeeds but
returns nothing.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.sol](patch/src/test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.sol);
[test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof_patch.sol](test/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_empty_delegatecall_seizes_position` (control, original code) | PASS: top-up reported successful, collateral still 1000, 1000 NEST seized |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Address: call to non-contract`; the wallet keeps 1000 NEST, nothing liquidated |
| `test_patched_topUpThroughLiveHyVMStillWorks` (functionality) | PASS: a live HyVM top-up raises collateral to 1500 and `liquidate()` reverts with `healthy` |
| `test_patched_returnDataAndRevertsPassThrough` (functionality) | PASS: a payload that returns data succeeds; a reverting payload still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wallet. "Go to the fix" stops on the new check right after the
delegatecall, where the empty success from `0xBEEF` is rejected.

## How to reproduce

```bash
cd 29664-lack-of-contract-existence-checks-on-low-level-calls-trailof_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.md
- Report: https://github.com/trailofbits/publications/blob/master/reviews/2023-02-nestedfinance-smartcontracts-securityreview.pdf
- Blamed helper: `CallHelper.functionDelegateCallUnverified`, quoted in that review (figure 2.3)
