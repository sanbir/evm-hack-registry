# Lucidly removeLiquidity never pays a pool whose token count is below 32

> **Vulnerability classes:** vuln/input-validation/fixed-array-length · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 200 of LP stays in a 2-token pool. The remove call pays 0 |
| **Vulnerable contract** | `Pool.removeLiquidity` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `amounts` is `uint256[32]`, so `amounts.length` is always 32 |

```mermaid
flowchart TD
    A["A 2-token pool holds 200 of liquidity for one LP"] --> B["removeLiquidity is called with a uint256 array of 32"]
    B --> C["VULN length 32 is not equal to numTokens 2"]
    C --> D["The call pays 0 and the 200 stays"]
    B --> E["Control uses a dynamic array of length 2"]
    E --> F["The LP is paid 200 and the reserves are cleared"]
```

## TL;DR

`removeLiquidity` takes `uint256[32]`. In Solidity that value's `.length` is the compile-time size, 32. The pool requires `amounts.length == numTokens`. A pool with 2 tokens can never pass.

The model seeds 200 of LP. The fixed-array call stores a payout of 0. The LP balance and the reserves both stay 200. The same amounts in a `uint256[]` of length 2 pay the 200 and clear both.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
function removeLiquidity(uint256[MAX_NUM_TOKENS] calldata amounts, address receiver) external returns (uint256 out) {
    uint256 given = amounts.length;
    if (given != numTokens) {
        lastOut = 0; // @> VULN: a uint256[32] always reports length 32, so a 2-token pool never pays
        return 0;
    }
}
```

The published function reverts on the length check. This model records 0 so the check is in the trace. Either way the LP is unpaid.

## Impact

Liquidity in any pool with fewer than 32 tokens cannot be removed through the quoted function. The 200 seeded here remains on the LP balance and in `liquidity`.

## Fix

**Take the amounts as a dynamic uint256[] so its length is the number of tokens passed.**
`removeLiquidity` takes `uint256[] calldata amounts` instead of `uint256[MAX_NUM_TOKENS] calldata amounts`.
The length check against `numTokens` stays. The storage layout and the function body are unchanged.

```diff
-    function removeLiquidity(uint256[MAX_NUM_TOKENS] calldata amounts, address receiver) external returns (uint256 out) {
+    function removeLiquidity(uint256[] calldata amounts, address receiver) external returns (uint256 out) { // FIX: one amount per pool token
         uint256 given = amounts.length;
         lastLen = given;
         uint256 expected = numTokens;
         lastExpected = expected;
         if (given != expected) {
             rejected = true;
-            lastOut = 0; // @> VULN: a uint256[32] always reports length 32, so a 2-token pool never pays
+            lastOut = 0; // only an array whose length really differs from numTokens is rejected now
             stuckLp = lpOf[receiver];
             stuckReserves = liquidity;
             return 0;
```

The patched copy of the PoC's `Exploit` passes the same two 100-ether amounts in a `uint256[]` of
length 2. A `uint256[32]` no longer matches the patched function's parameter type:

```diff
-        uint256[32] memory amounts;
+        uint256[] memory amounts = new uint256[](2); // the patched ABI takes one amount per pool token
```

**Why it stops the exploit.** In the vulnerable run `amounts.length` is the compile-time 32, so a
2-token pool always takes the reject branch and pays 0. With a dynamic array the length is the
number of amounts passed, 2. It equals `numTokens`, so the LP is paid its 200, its LP balance is
cleared and `liquidity` drops to 0. The run's own check `require(out == 0, "paid")` then reverts
with `paid`, and no LOCKED-LP is marked. An array whose length is not `numTokens` (32 or 3
entries) is still rejected and pays nothing.

**Provenance.** This is Pashov's recommendation for Lucidly H-06 ([report](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)):
a dynamic `uint256[]` for `addLiquidity`, and the same change for `removeLiquidity`. The report
names a fixes-review commit of `lucidlyfi/lucidly-core-v1` but gives no fix status for H-06, and
that repository is not public, so the shipped change could not be checked. The PoC models only
`removeLiquidity`, so the patch changes that function.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num.sol](patch/src/test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num.sol);
[test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num_patch.sol](test/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fixed_array_pays_nothing` (control, original code) | PASS: payout 0; LP balance and `liquidity` stay 200; 200 LOCKED-LP marked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `paid`; no marker; the same removal outside the run pays 200 and clears LP balance and `liquidity` |
| `test_patched_lpsCanRemoveLiquidity` | PASS: two LPs remove 120 and 80 in turn; the pool ends at 0 |
| `test_patched_wrongLengthStillRejected` | PASS: arrays of 32 and 3 entries pay 0; LP balance and `liquidity` stay 200 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new `removeLiquidity` signature,
where the two amounts arrive as a dynamic array of length 2.

## How to reproduce

```bash
cd 36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num_exp
forge test -vv
```

`test_exploit_fixed_array_pays_nothing` asserts the payout is 0 and both balances stay 200. `test_control_dynamic_array_pays_200` asserts the dynamic array pays 200.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/36346-h-06-impossible-to-addremove-liquidity-if-numtokens-max-num.md
