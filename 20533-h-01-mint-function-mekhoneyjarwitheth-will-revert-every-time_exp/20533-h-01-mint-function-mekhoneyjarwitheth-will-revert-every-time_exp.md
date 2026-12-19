# BearCave — mekHoneyJarWithETH reverts on every paid mint

> **Vulnerability classes:** vuln/logic/missing-check · vuln/input-validation/missing

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time.md -->
<!-- date: 2023-03 -->

## Key info

| | |
|---|---|
| **Protocol** | BearCave / HoneyBox |
| **Finding** | Pashov H-01, AuditVault 20533 |
| **Vulnerable code** | `HoneyBox.mekHoneyJarWithETH` |
| **Harm** | A mint priced at 0.1 ETH reverts. `minted` stays 0. The buyer keeps the 0.1 ETH. The payable control mints 1 jar and holds the 0.1 ETH. |
| **Chain** | local synthetic |

## TL;DR

`mekHoneyJarWithETH` prices the mint with the ETH attached to the call, but the function is not `payable`. Every call that sends the price reverts in the dispatcher and never mints. A call with no ETH enters the body, reads call value 0, and reverts `WrongAmount_ETH`.

## The vulnerable code

The audited signature, from the review diff:

```solidity
function mekHoneyJarWithETH(uint8 bundleId_, uint256 amount_) external returns (uint256) {
    uint256 expected = PRICE * amount_;
    uint256 paid;
    assembly {
        paid := callvalue()
    }
    // @> VULN: callvalue is 0 because this function is not payable, so the price check reverts
    if (paid != expected) revert WrongAmount_ETH(expected, paid);
    minted += amount_;
    return minted;
}
```

solc 0.8.27 rejects `msg.value` in a non-payable function, so the reduction reads `callvalue()`, which is the same opcode. The review's fix is to add `payable`.

## Root cause

The price check and the Solidity mutability disagree. Non-payable functions cannot receive ETH, so the only value the check can ever observe is 0, and 0 is not the mint price.

## Preconditions

`PRICE` is 0.1 ETH. The buyer asks for 1 jar. No other role is involved.

## Attack walkthrough

1. The buyer calls `mekHoneyJarWithETH(1, 1)` with 0.1 ETH. The call reverts. `minted` is 0. The box holds 0 ETH.
2. The buyer calls the same function with no ETH, which is the only way to enter the body.
3. `callvalue()` is 0. The price check reverts. `minted` is still 0.
4. The buyer still holds 0.1 ETH.

The payable control accepts 0.1 ETH, mints 1 jar, and the box balance is 0.1 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Buyer calls mekHoneyJarWithETH with 0.1 ETH"] --> B["Dispatcher reverts because the function is not payable"]
    B --> C["Zero-value call enters the body"]
    C --> D["VULN: callvalue is 0 against a 0.1 ETH price"]
    D --> E["WrongAmount reverts and minted stays 0"]
    E --> F["Buyer still holds the 0.1 ETH"]
    F --> G["Payable control mints 1 jar and keeps the 0.1 ETH"]
```

## Impact

The public ETH mint path cannot be used. Buyers who send the listed price get a revert and no jar. In this reduction that is one jar at 0.1 ETH that never mints. The ERC20 mint path is a separate function and is not what this call does.

## Remediation

Mark `mekHoneyJarWithETH` `payable`, which is the one-line diff in the review.

## Fix

**Mark mekHoneyJarWithETH payable so a paid mint is accepted.** `mekHoneyJarWithETH` is marked `payable`. Storage layout and the other functions are unchanged. The price check still reads `callvalue()`. Comments in the patched file are updated so they describe the payable function.

```diff
     uint256 public constant PRICE = 0.1 ether;
     uint256 public minted;

-    // Audited signature: external, not payable (Pashov diff).
+    // H-01 fix: payable, matching the audited one-line diff.
     // solc 0.8.27 rejects msg.value in a non-payable function, so the price
     // read is callvalue(), which is the same opcode.
-    function mekHoneyJarWithETH(uint8 bundleId_, uint256 amount_) external returns (uint256) {
+    function mekHoneyJarWithETH(uint8 bundleId_, uint256 amount_) external payable returns (uint256) {
         bundleId_;
         uint256 expected = PRICE * amount_;
         uint256 paid;
         assembly {
             paid := callvalue()
         }
-        // @> VULN: callvalue is 0 because this function is not payable, so the price check reverts
+        // callvalue is the ETH attached to this payable call and must equal the price.
         if (paid != expected) revert WrongAmount_ETH(expected, paid);
         minted += amount_;
         return minted;
```

**Why it stops the exploit.** A call with 0.1 ETH used to revert in the dispatcher, and a zero-value call reverted `WrongAmount_ETH`, so `minted` stayed 0 and the buyer kept the 0.1 ETH. The payable function accepts that 0.1 ETH. `callvalue` equals `PRICE`, the box mints 1 jar, and `Exploit.run` hits `require(!paidOk, "value call must revert")`. The run reverts with that string and the mint rolls back. Calling `mekHoneyJarWithETH` directly on the same box then returns id 1 and the box holds 0.1 ETH.

**Provenance.** This is the fix HoneyJar shipped in [honeyjar-contracts-v2 `51f144f4`](https://github.com/0xHoneyJar/honeyjar-contracts-v2/blob/51f144f424ea64781966443e1afd2df21198887d/src/HoneyBox.sol#L305) (PR #10, "H-01: adding payable + test"). It is the same one-line change as Pashov H-01. That commit also changes other findings; this patch takes only `payable`. The reduction keeps `callvalue()` because solc 0.8.27 rejects `msg.value` on a non-payable function, and that opcode is what `_distributeETHAndMintHoneyJar` uses for `msg.value`.

**Verified with Foundry.** The patched copy is [patch/src/test/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time.sol](patch/src/test/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time.sol). [test/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time_patch.sol](test/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time_patch.sol) runs the same `Exploit` against it.

```bash
cd 20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_eth_mint_reverts_and_mints_nothing` (control, original code) | PASS: paid call reverts, `minted` is 0, the box holds 0, the buyer keeps 0.1 ETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `value call must revert`; the mint rolls back (`minted` 0, box 0); a direct mint then returns id 1 and the box holds 0.1 ETH |
| `test_patched_paidMintTakesThePrice` (functionality) | PASS: 1 jar for 0.1 ETH, then 2 jars for 0.2 ETH (`minted` 3, balance 0.3 ETH); paying 0 or 0.2 ETH for one jar reverts `WrongAmount_ETH` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the payable mint. "Go to the fix" stops on the price check, which now sees the attached 0.1 ETH.

## How to reproduce

```bash
cd 20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/20533-h-01-mint-function-mekhoneyjarwitheth-will-revert-every-time.md
- Pashov report path cited by the finding: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-03-01-BearCave.md
