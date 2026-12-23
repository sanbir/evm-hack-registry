# Pool accepts input when output token has no code — silent transfer failure

> **Vulnerability classes:** vuln/dependency/unchecked-return-value · vuln/input-validation/missing
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.md -->
<!-- date: 2021-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A swapper loses input tokens without receiving output |
| **Vulnerable contract** | `Transfers.safeTransfer` / `safeTransferFrom` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Pool` and `MockToken` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-02 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Low-level call lacks contract-existence check |

## TL;DR

Solidity low-level calls to an account with no code return success. The pool therefore accepts 1,000 input tokens while its “output token” call to a non-deployed address moves nothing.

## Background

The Primitive review calls out this exact `Transfers`/`TransferHelper` pattern. The local pool keeps the vulnerable call semantics and makes the loss observable.

## The vulnerable code

```solidity
(bool success, bytes memory data) = token.call(
    abi.encodeWithSignature("transfer(address,uint256)", to, value)
);
require(success && (data.length == 0 || abi.decode(data, (bool))), "Transfer fail");
```

## Root cause

The helper validates only the boolean/return-data convention, not `token.code.length > 0`.

## Preconditions

- The pool can be configured with a destroyed or not-yet-deployed token address.
- A swap transfers input before attempting the output transfer.

## Attack walkthrough

1. `Exploit` mints 1,000 input tokens and swaps to address `0xBEEF`.
2. The nonexistent output call returns success with empty data.
3. The `Proof` event at [output.txt:380](output.txt) shows 1,000 input tokens in the pool and zero output.

## Diagrams

```mermaid
sequenceDiagram
    participant U as Swapper
    participant P as Pool
    participant N as No-code address
    U->>P: transferFrom(input, 1000)
    P->>N: low-level transfer(1000)
    N-->>P: success, empty return data
    P-->>U: swap succeeds with no output
```

## Remediation

Require `token.code.length > 0` before low-level calls, use vetted `SafeERC20`, and atomically validate both token addresses before taking input.

## Fix

**Check that the token has code before the low-level transfer calls.** `Transfers.safeTransfer`
and `Transfers.safeTransferFrom` each gain one `require(token.code.length > 0, ...)` before the
`call`. Nothing else changes: the return-data check, `Pool`, the storage layout and the interface
are as before.

```diff
 library Transfers {
     function safeTransfer(address token, address to, uint256 value) internal {
-        // @> A call to a non-existent token returns success without moving tokens.
+        require(token.code.length > 0, "Token has no code"); // FIX: a call to an account with no code would succeed
         (bool success, bytes memory data) = token.call(abi.encodeWithSignature("transfer(address,uint256)", to, value));
         require(success && (data.length == 0 || abi.decode(data, (bool))), "Transfer fail");
     }
     function safeTransferFrom(address token, address from, address to, uint256 value) internal {
+        require(token.code.length > 0, "Token has no code"); // FIX: same existence check before transferFrom
         (bool success, bytes memory data) = token.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", from, to, value));
         require(success && (data.length == 0 || abi.decode(data, (bool))), "TransferFrom fail");
     }
```

**Why it stops the exploit.** The loss comes from the output transfer to `0xBEEF`: a call to an
address with no code succeeds with empty return data, which the old check accepted. With the fix,
`swap` still takes the 1,000 input tokens first, then `safeTransfer` on `0xBEEF` reverts with
`Token has no code`. The revert unwinds the input transfer as well, so the swapper keeps all 1,000
input tokens and the pool holds none. The same check in `safeTransferFrom` stops the mirror case:
a swap whose input token has no code no longer pays out the output token for free.

**Provenance.** Trail of Bits' short-term recommendation for TOB-PTV-1: add a contract existence
check before the low-level calls in `Transfers.safeTransfer`, `TransferHelper.safeTransfer` and
`TransferHelper.safeTransferFrom`. The report's fix log (reviewed February 11, 2022) lists
TOB-PTV-1 as Not Fixed, so there is no Primitive fix commit to adopt. The PoC folds both helpers
into one `Transfers` library, so the check goes into both of its functions.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.sol](patch/src/test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.sol);
[test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con_patch.sol](test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: swap to `0xBEEF` succeeds; the pool holds the 1,000 input tokens, no output is paid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Token has no code`; the same swap step by step reverts, the swapper keeps 1,000 input tokens, the pool holds 0 |
| `test_patched_swapBetweenDeployedTokensWorks` (functionality) | PASS: a swap between two deployed tokens moves 1,000 in and 1,000 out; a swap with a no-code input token reverts and the pool keeps its 500 output tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed library. "Go to the fix" opens the `Pool` that `run()` creates and
stops on line 16, the new check in `safeTransfer` that reverts on `0xBEEF`. "Watch the exploit
fail" also shows the input token passing the same check on line 21 first.

## How to reproduce

```bash
cd evm-hack-registry/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.md)
- [Trail of Bits Primitive review](https://github.com/trailofbits/publications/blob/master/reviews/Primitive.pdf)
- [Synthetic test](test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/Primitive.pdf*
