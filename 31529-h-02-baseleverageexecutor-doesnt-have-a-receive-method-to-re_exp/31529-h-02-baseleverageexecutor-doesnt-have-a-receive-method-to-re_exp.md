# Tapioca BaseLeverageExecutor — WETH withdraw reverts with no receive()

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Tapioca DAO |
| **Finding** | Pashov 2024-02 H-02, AuditVault 31529 |
| **Vulnerable code** | `BaseLeverageExecutor._handleToftWrapToSender` |
| **Harm** | 1 ETH stuck in WETH. The user receives 0. |
| **Chain** | local synthetic |

## TL;DR

When the leverage output is the ETH tOFT, the executor calls `weth.withdraw` and then wraps the ETH. `WETH9.withdraw` sends ETH back to the caller. `BaseLeverageExecutor` has no `receive()` or `fallback`, so the send reverts, the whole unwrap reverts, and the 1 ETH stays in WETH. Adding `receive()` lets the withdraw complete and pays the user 1 ETH.

## The vulnerable code

```solidity
if (toftErc20 == address(0)) {
    // If the tOFT is for ETH, withdraw from WETH and wrap it.
    // @> VULN: weth.withdraw sends ETH here, and this contract has no receive()
    weth.withdraw(amountOut);
    ITOFT(tokenOut).wrap{value: amountOut}(address(this), wrapsTo, amountOut);
}
```

`erc20()` on the ETH tOFT is `address(0)`, so this is the only arm that runs. `sendBack` is true, so a successful wrap would forward the ETH to the caller.

## Root cause

`withdraw` is an ETH-bearing callback into the executor. The contract can call WETH, but it cannot accept the ETH WETH sends back. The later `wrap{value:}` is never reached.

## Preconditions

The executor holds 1 WETH, the stand-in for swap output. WETH holds the matching 1 ETH. The chosen output token is the ETH tOFT.

## Attack walkthrough

1. The user sends 1 ETH into `fund`. The executor deposits it and holds 1 WETH.
2. `getAsset` reads `erc20() == address(0)` and calls `weth.withdraw(1 ether)`.
3. WETH burns nothing that sticks: `transfer` of 1 ETH to the executor reverts.
4. The user balance stays 0. WETH still holds 1 ETH. The executor still holds 1 WETH.

The control is the same executor with `receive() external payable {}`. `withdraw` succeeds, `wrap` forwards 1 ETH to the user, and WETH ends at 0.

## Diagrams

```mermaid
flowchart TD
    A["Executor holds 1 WETH and WETH holds 1 ETH"] --> B["Output tOFT is the ETH tOFT"]
    B --> C["VULN: weth.withdraw sends 1 ETH to the executor"]
    C --> D["Executor has no receive so the transfer reverts"]
    D --> E["wrap is never called"]
    E --> F["1 ETH stays stuck in WETH and the user gets 0"]
```

## Impact

Any leverage call that finishes in the ETH tOFT reverts. The 1 ETH that was wrapped for that call stays in WETH. The user is paid 0. With `receive()`, the same call pays the user 1 ETH.

## Remediation

Add `receive() external payable {}` to `BaseLeverageExecutor`. Child executors that already declare it can drop the duplicate.

## Fix

**Give BaseLeverageExecutor a receive() so weth.withdraw can pay it.** The executor gains one
function, `receive() external payable {}`, right after its constructor. Its storage, its external
functions and `_handleToftWrapToSender` are unchanged. This is the fix Tapioca shipped: the
[Tapioca-bar `BaseLeverageExecutor`](https://github.com/sherlock-audit/2024-02-tapioca/blob/main/Tapioca-bar/contracts/markets/leverage/BaseLeverageExecutor.sol#L65)
frozen for the Sherlock 2024-02 contest declares the same `receive()` at the same place.

```diff
         weth = _weth;
     }
 
+    receive() external payable {}
+
     /// Swap output left N WETH on this contract. Deposit is the stand-in for that swap.
     function fund() external payable {
         weth.deposit{value: msg.value}();
@@
         if (toftErc20 == address(0)) {
             // If the tOFT is for ETH, withdraw from WETH and wrap it.
-            // @> VULN: weth.withdraw sends ETH here, and this contract has no receive()
+            // FIX: weth.withdraw sends ETH here, and receive() above now accepts it
             weth.withdraw(amountOut);
             ITOFT(tokenOut).wrap{value: amountOut}(address(this), wrapsTo, amountOut);
@@
 contract BaseLeverageExecutorFixed is BaseLeverageExecutor {
     constructor(WETH9 _weth) BaseLeverageExecutor(_weth) {}
 
-    receive() external payable {}
+    // receive() is now inherited from BaseLeverageExecutor (a second one would not compile)
 }
@@
         require(userReceived == 0, "user was paid");
     }
+
+    /// The leverage user must accept the ETH the tOFT forwards once the unwrap succeeds.
+    receive() external payable {}
 }
```

**Why it stops the exploit.** The harm comes from `weth.withdraw(1 ether)`. WETH sends the 1 ETH
back to the executor, the executor rejects it, and the whole unwrap reverts with the 1 ETH still in
WETH. With `receive()` the transfer is accepted, `withdraw` completes, `wrap{value: 1 ether}` runs,
and the ETH tOFT forwards 1 ETH to the user. WETH ends at 0 and the executor at 0 WETH. The PoC's
`run()` requires the unwrap to revert, so on the patched code it reverts with `unwrap must revert`
and is rolled back. Running the same `fund` and `getAsset` on the same patched executor pays the
caller exactly 1 ETH.

**Provenance.** Pashov H-02 recommends adding `receive()` to `BaseLeverageExecutor` and removing it
from `SimpleLeverageExecutor`. In Tapioca's code for the Sherlock 2024-02 contest,
`BaseLeverageExecutor` has the `receive()` and `SimpleLeverageExecutor` no longer declares one, so
the recommendation was shipped as written. Two follow-on edits keep this PoC compiling and runnable.
The child `BaseLeverageExecutorFixed` drops its own `receive()`: it now inherits one, and a second
non-override `receive()` does not compile. This mirrors the `SimpleLeverageExecutor` cleanup. The
leverage user (`Exploit`) gets a `receive()` so it can accept the payout. Without it the tOFT's
forward to the user would revert, and the patched run would still leave 1 ETH in WETH. Its `run()`
is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re.sol](patch/src/test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re.sol);
[test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re_patch.sol](test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_eth_stuck_in_weth` (control, original code) | PASS: the unwrap reverts, 1 ETH stays in WETH, the executor keeps 1 WETH, the user receives 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `unwrap must revert`; WETH holds 0 ETH, the executor holds 0 WETH; the same `fund` + `getAsset` on the patched executor pays the caller 1 ETH |
| `test_patched_partialUnwrapAndChildExecutorWork` (functionality) | PASS: from 2 WETH, `getAsset` for 0.5 pays 0.5 ETH and leaves 1.5 WETH; over-asking still reverts with `WETH: burn`; the child executor inherits `receive()` and pays 1 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed executor. "Go to the fix" stops where WETH's 1 ETH transfer enters the
executor and is accepted by the new `receive()`.

## How to reproduce

```bash
cd 31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re.md
- Pashov report: https://github.com/solodit/solodit_content/blob/main/reports/Pashov Audit Group/2024-02-01-TapiocaDAO.md
