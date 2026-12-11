# Radiant swapWethToRdnt sells RDNT and pays the caller in WETH

> **Vulnerability classes:** vuln/logic/wrong-order · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 WETH paid to a permissionless caller while 100 RDNT of helper inventory is sold |
| **Vulnerable contract** | `BalancerPoolHelper.swapWethToRdnt` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Input and output tokens are reversed on the WETH to RDNT swap |

## TL;DR

`swapWethToRdnt` is supposed to swap WETH for RDNT. The quoted call passes `RDNT_ADDRESS` as tokenIn and `REAL_WETH_ADDR` as tokenOut. Any caller can spend the helper's RDNT inventory and receive WETH. In the PoC that is 100 WETH out and 100 RDNT gone. The control passes WETH then RDNT, so the same inventory is untouched and the caller receives RDNT.

## Background

Pashov Audit Group, Radiant. `BalancerPoolHelper.swapWethToRdnt` builds a Balancer swap on the WETH/RDNT pool and sets the recipient to `msg.sender`. The report's diff swaps the first two arguments of `_swap`.

## The vulnerable code

```solidity
amountOut = this._swap(RDNT_ADDRESS, REAL_WETH_ADDR, _wethAmount, _minAmountOut, WETH_RDNT_POOL_ID, msg.sender);
```

`_swap` transfers `tokenIn` from the helper into the pool and asks the pool to pay `tokenOut` to the recipient.

## Root cause

The argument order does not match the function name. WETH is never pulled. RDNT is. The pool then sends WETH to the caller. A zero `minAmountOut` does not stop it.

## Preconditions

- The helper holds RDNT (here, 100).
- The pool can pay the same amount of WETH.
- `swapWethToRdnt` is callable without an admin check.

## Attack walkthrough

1. The helper is seeded with 100 RDNT. The pool holds 1000 of each token.
2. The caller invokes `swapWethToRdnt(100, 0)` and does not send WETH.
3. `_swap` transfers 100 RDNT from the helper into the pool.
4. The pool transfers 100 WETH to the caller.
5. The helper's RDNT balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Caller invokes swapWethToRdnt with 100"] --> B["VULN: _swap is called with RDNT then WETH"]
    B --> C["Helper transfers 100 RDNT into the pool"]
    C --> D["Pool transfers 100 WETH to the caller"]
    D --> E["Helper RDNT inventory is empty"]
    B --> F["Control calls _swap with WETH then RDNT"]
    F --> G["RDNT inventory stays and the caller receives RDNT"]
```

## Impact

The caller is paid 100 WETH that the swap was not supposed to send, and the protocol's 100 RDNT inventory is sold. The corrected order spends WETH that was deposited for the swap and leaves the RDNT inventory at 100.

## Remediation

Pass WETH as tokenIn and RDNT as tokenOut, matching the report diff:

```solidity
_swap(wethAddr, RDNT_ADDRESS, _wethAmount, _minAmountOut, WETH_RDNT_POOL_ID, msg.sender);
```

## Fix

**Pass WETH as tokenIn and RDNT as tokenOut in swapWethToRdnt.** The `_swap` call in
`swapWethToRdnt` gets its first two arguments in the right order, and the two comments above it
are updated. `_swap`, the storage layout and the interface are unchanged.

```diff
-    /// Quoted bug: tokenIn is RDNT and tokenOut is WETH.
+    /// Fixed: tokenIn is WETH and tokenOut is RDNT, as the function name says.
     function swapWethToRdnt(uint256 _wethAmount, uint256 _minAmountOut) external returns (uint256 amountOut) {
-        // @> VULN: input and output tokens are reversed (RDNT -> WETH)
-        amountOut = this._swap(RDNT_ADDRESS, REAL_WETH_ADDR, _wethAmount, _minAmountOut, WETH_RDNT_POOL_ID, msg.sender);
+        // FIX: WETH is the input and RDNT the output (WETH -> RDNT)
+        amountOut = this._swap(REAL_WETH_ADDR, RDNT_ADDRESS, _wethAmount, _minAmountOut, WETH_RDNT_POOL_ID, msg.sender);
     }
```

**Why it stops the exploit.** The attack relies on `_swap` spending the helper's RDNT and paying
WETH to `msg.sender`. With the fix, `tokenIn` is WETH, so `_swap` has to transfer 100 WETH from the
helper into the pool. The caller sent none and the helper holds none, so the WETH transfer
underflows and reverts with `Panic(0x11)`. The whole `run()` is rolled back: the helper keeps its
100 RDNT, the pool keeps its 1000 WETH and 1000 RDNT, and the caller receives no WETH. When WETH has
been delivered to the helper for the swap, the same function pays RDNT out and leaves the RDNT
inventory alone.

**Provenance.** Pashov Audit Group's recommendation for C-01
([report](https://github.com/pashov/audits/blob/master/team/md/Radiant-security-review.md)): swap
the first two arguments of `_swap`. The report lists a fixes commit in `radiant-capital/v2-core`
(`11447f34`), but that repository is not public, so the shipped code could not be checked. The
recommendation uses `wethAddr`, a second WETH variable of the real helper; the PoC's helper only
has `REAL_WETH_ADDR`, which the patch uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov.sol](patch/src/test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov.sol);
[test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov_patch.sol](test/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_reversed_swap_pays_weth_from_rdnt_inventory` (control, original code) | PASS: caller receives 100 WETH, helper RDNT 100 → 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; helper keeps 100 RDNT, caller has 0 WETH, pool keeps 1000 WETH |
| `test_patched_swapWethToRdntPaysRdnt` (functionality) | PASS: 40 WETH in, 40 RDNT out to the caller, RDNT inventory stays 100; the slippage floor still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed helper. "Go to the fix" stops on the corrected `_swap` call; the
walkthrough follows it to the WETH transfer that underflows.

## How to reproduce

```bash
cd 31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov_exp
forge test -vv
```

`test_reversed_swap_pays_weth_from_rdnt_inventory` asserts the caller received 100 WETH and the helper's RDNT is 0. `test_control_weth_in_rdnt_out_keeps_inventory` asserts the RDNT inventory is unchanged and the caller received 100 RDNT instead of WETH.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31661-c-01-incorrect-token-order-passed-for-weth-rdnt-swaps-pashov.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Radiant-security-review.md
