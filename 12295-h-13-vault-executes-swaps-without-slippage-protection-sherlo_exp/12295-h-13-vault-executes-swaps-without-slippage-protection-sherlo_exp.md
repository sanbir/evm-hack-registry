# Derby: the vault quotes its own slippage inside the swap

> **Vulnerability classes:** `vuln/defi/slippage` · `vuln/defi/sandwich-attack`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo.md -->
<!-- date: 2023-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Vault receives 204.6 TOKEN_OUT instead of 333.3. Searcher gains 242.7 TOKEN_IN |
| **Vulnerable contract** | `SwapVault.swapTokensMulti` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | min-out is a same-transaction spot quote |

## TL;DR

`swapTokensMulti` sets `amountOutMinimum` from `quoteExactInput` and then swaps. The quote reads the pool after any earlier trade in the same transaction. A searcher sells 333 TOKEN_IN first. The vault's 500 TOKEN_IN sale clears that quote and receives 204.6 TOKEN_OUT. The untouched pool would have paid 333.3. The searcher sells the output token back and finishes 242.7 TOKEN_IN ahead.

## The vulnerable code

```solidity
uint256 amountOutMinimum = IQuoter(address(router)).quoteExactInput(path, amount);
// @> VULN: min-out is the in-transaction spot quote
ISwapRouter(address(router)).exactInput(params);
```

The Sherlock recommendation is to take the minimum from calldata, computed before the transaction.

## Root cause

A minimum computed from the pool you are about to trade is equal to the fill you are about to receive. It rejects nothing that the pool itself would return. Sandwich protection has to be fixed before the searcher's trade.

## Preconditions

- A constant-product pool holds 1000 TOKEN_IN and 1000 TOKEN_OUT.
- The vault holds 500 TOKEN_IN and will swap all of it.
- The searcher can trade the same pool in the same transaction.

## Attack walkthrough

1. Record the fair output of 500 into the untouched pool: 333.3 TOKEN_OUT.
2. Searcher sells 333 TOKEN_IN and takes TOKEN_OUT out of the pool.
3. Vault calls `swapTokensMulti`. The quote is now the bad price, and that number is the minimum.
4. The swap succeeds. The vault's TOKEN_OUT balance is 204.6.
5. Searcher sells the TOKEN_OUT back. TOKEN_IN balance is 242.7 above the pre-trade capital.

## Diagrams

```mermaid
flowchart TD
    A["Pool is 1000 TOKEN_IN and 1000 TOKEN_OUT"] --> B["Searcher sells 333 TOKEN_IN"]
    B --> C["Vault calls swapTokensMulti with 500"]
    C --> D["VULN quoteExactInput of the moved pool becomes amountOutMinimum"]
    D --> E["Vault receives 204.6 instead of 333.3"]
    E --> F["Searcher sells TOKEN_OUT back and keeps 242.7 TOKEN_IN"]
```

## Impact

Reward and claim swaps pay the searcher the difference. Here that difference is 242.7 TOKEN_IN taken from the vault's 500 TOKEN_IN sale. A swap that quotes before the pool is touched fills the vault for the full 333.3 and leaves the searcher's 333 TOKEN_IN untouched.

## Remediation

Pass `amountOutMinimum` in from the caller. Do not call the quoter in the same transaction as the swap.

## Fix

**Take the swap's minimum output from the caller instead of quoting the live pool.**
`swapTokensMulti` gets an `amountOutMinimum` parameter, quoted by the caller before the transaction,
and the in-transaction `quoteExactInput` call is removed. The rest of the swap, the storage layout and
the router are unchanged. This is the fix Derby shipped for this finding: a user-defined `amountOutMin`
in the swap parameters ([Sherlock issue 64](https://github.com/sherlock-audit/2023-01-derby-judging/issues/64),
Derby PR #223).

```diff
-    function swapTokensMulti(uint256 amount) external returns (uint256) {
-        uint256 amountOutMinimum = IQuoter(address(router)).quoteExactInput(
-            abi.encodePacked(address(tokenIn), uint24(3000), address(tokenOut)),
-            amount
-        ); // @> VULN: min-out is the in-transaction spot quote, so a sandwich already in this tx sets the floor
+    function swapTokensMulti(uint256 amount, uint256 amountOutMinimum) external returns (uint256) {
+        // FIX: amountOutMinimum is the caller's floor, quoted off-chain before this transaction
+        // and passed in calldata (Derby's fix added SwapInOut.amountOutMin). The vault no longer
+        // quotes the pool it is about to trade: a same-transaction quote already includes any
+        // earlier trade in this transaction, so it could never reject a sandwiched fill.
 
         uint256 balanceBefore = tokenOut.balanceOf(address(this));
```

The patched copy of the PoC's `Exploit` still sends the same `swapTokensMulti(uint256)` calldata. It
goes through a one-function interface, because the patched vault no longer declares that function:

```diff
-        vaultGot = vault.swapTokensMulti(500 ether);
+        vaultGot = ISwapVaultV1(address(vault)).swapTokensMulti(500 ether);
```

**Why it stops the exploit.** The attack depends on the vault taking its minimum from the pool the
searcher has just moved. With the fix the floor comes from the caller, quoted on the untouched pool
(333.3 TOKEN_OUT). After the searcher's 333 TOKEN_IN sell the vault's 500 TOKEN_IN would fill only
204.6, so the router rejects the swap with `Too little received`. The self-quoting one-argument
entry point is gone, so the unchanged `Exploit` reverts at the vault call and `run()` reverts with
it. The front-run sell is undone as well: the vault keeps its 500 TOKEN_IN, the pool stays at
1000/1000 and the searcher ends with its own 333 TOKEN_IN and no profit.

**Provenance.** Sherlock recommended passing the slippage parameters in calldata. Derby did that in
PR #223 and added further checks in PR #233 after the fix review; both are linked in the issue
thread. The Derby repository is no longer public, so the patch follows the fix as the thread
describes it. This model has no `_rewardSwap` shortcut, so the quoter call is removed entirely. The
model router already enforces `amountOutMinimum`, so the extra balance check from PR #233 is not
repeated.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo.sol](patch/src/test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo.sol);
[test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo_patch.sol](test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sandwich_underpays_the_vault` (control, original code) | PASS: vault filled 204.6 TOKEN_OUT against a fair 333.3; searcher profit 242.7 TOKEN_IN |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts at the vault call; vault keeps 500 TOKEN_IN and 0 TOKEN_OUT, pool 1000/1000, searcher 333 TOKEN_IN, profit 0 |
| `test_patched_sandwichedSwapRevertsOnCallerFloor` | PASS: caller's floor is the pre-trade quote minus 1% (330); after a 333 TOKEN_IN front-run the fill would be 204.6 and the swap reverts with `Too little received` |
| `test_patched_swapWithCallerFloorFillsFair` | PASS: on the untouched pool the vault swaps 500 TOKEN_IN for 333.3 TOKEN_OUT with the caller's floor |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops in `SwapVault` on `contract SwapVault {`, the
dispatcher that rejects the old one-argument selector; the fixed `swapTokensMulti(amount, amountOutMinimum)`
is a few lines below and does not run, because the unchanged exploit never calls it.

## How to reproduce

```bash
cd 12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo.md
- Sherlock issue 64: https://github.com/sherlock-audit/2023-01-derby-judging/issues/64
- Swap library: https://github.com/sherlock-audit/2023-01-derby/blob/main/derby-yield-optimiser/contracts/libraries/Swap.sol#L60-L97
