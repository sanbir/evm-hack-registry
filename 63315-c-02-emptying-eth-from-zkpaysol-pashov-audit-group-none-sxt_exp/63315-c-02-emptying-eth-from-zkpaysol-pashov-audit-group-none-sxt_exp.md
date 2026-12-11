# ZKPay: emptying ETH via a NATIVE query that pays nothing

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 63315 -->

## Root cause

handleQueryPayment credits actualAmountReceived=tokenAmount for NATIVE without checking msg.value, so an attacker credits a 10 ETH payment sending 0 ETH then cancels to withdraw 10 ETH it never deposited, draining the contract.

```solidity
        if (assetAddress == NATIVE_ADDRESS) {
            actualAmountReceived = tokenAmount; // @> VULN (this line)
```

## Why it's exploitable here

handleQueryPayment credits actualAmountReceived=tokenAmount for NATIVE without checking msg.value, so an attacker credits a 10 ETH payment sending 0 ETH then cancels to withdraw 10 ETH it never deposited, draining the contract.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Vulnerable line"]
  H["handleQueryPayment credits actualAmountReceived=tokenAmount "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L61** — Step: Executes `function convertToUsd(mapping(address => PaymentAsset) storage, address, uint248 amt) internal pure returns (uint248) {`
2. **L72** — Step: Executes `queryHash = keccak256(abi.encode(msg.sender, nonce++));`
3. **L79** — Step: Executes `uint248 tokenAmount`
4. **L85** — Step: Executes `if (assetAddress == NATIVE_ADDRESS) {`
5. **L86** — Vulnerable line: Executes `actualAmountReceived = tokenAmount;`
6. **L95** — Step: Executes `amountInUSD = convertToUsd(_assetsRef, assetAddress, actualAmountReceived);`
7. **L114** — Step: Executes `contract Exploit {`

## Fix

**Refuse the native token as a query payment asset.** `isSupported()` now returns false for
`NATIVE_ADDRESS` when the payment type is `Query`, and `handleQueryPayment()` loses its NATIVE
branch, so a query is only ever credited with the ERC20 tokens that actually arrived (balance
delta). No state variable, function signature or other code path changes. This is the change
in the post-audit ZKPay source ([v0.16.1, `AssetManagement.sol`](https://github.com/spaceandtimefdn/sxt-zkpay-contracts/blob/2cf3198c05d6772fbe584d82b264b45919734f42/src/libraries/AssetManagement.sol#L153-L243)).

```diff
-    function isSupported(mapping(address => PaymentAsset) storage a, address asset, PaymentType) internal view returns (bool) {
+    function isSupported(mapping(address => PaymentAsset) storage a, address asset, PaymentType paymentType) internal view returns (bool) {
+        if (asset == NATIVE_ADDRESS && paymentType == PaymentType.Query) return false; // FIX: query() is ERC20-only, the native token is never a query payment asset
         return a[asset].supported;
     }
```

```diff
-        if (assetAddress == NATIVE_ADDRESS) {
-            actualAmountReceived = tokenAmount; // @> VULN: credits tokenAmount for NATIVE without checking msg.value == tokenAmount, so a caller sending 0 ETH is credited a large ETH payment
-        } else {
-            uint256 balanceBefore = IERC20(assetAddress).balanceOf(address(this));
-            IERC20(assetAddress).safeTransferFrom(msg.sender, address(this), tokenAmount);
-            uint256 balanceAfter = IERC20(assetAddress).balanceOf(address(this));
+        // FIX: no NATIVE branch any more: the amount credited is always what actually arrived
+        uint256 balanceBefore = IERC20(assetAddress).balanceOf(address(this));
+        IERC20(assetAddress).safeTransferFrom(msg.sender, address(this), tokenAmount);
+        uint256 balanceAfter = IERC20(assetAddress).balanceOf(address(this));
 
-            actualAmountReceived = uint248(balanceAfter - balanceBefore);
-        }
+        actualAmountReceived = uint248(balanceAfter - balanceBefore);
```

**Why it stops the exploit.** The attack needs ZKPay to book a 10 ETH query payment for a call
that sent 0 ETH, so that `cancelQuery()` can refund it. With the fix the support check fails for
`query(NATIVE, 10 ETH)` and `handleQueryPayment()` reverts with
`AssetIsNotSupportedForThisMethod`: no escrow is booked, nothing can be cancelled, and the
attacker's `run()` reverts as a whole. Against a pool already holding 10 ETH of honest funds,
the same zero-ETH query reverts and ZKPay keeps all 10 ETH.

**Provenance.** Pashov's recommendation was `require(asset != NATIVE_ADDRESS)` at the top of
`ZKPay.query()`. Space and Time fixed it one level down instead: in the post-audit source
(v0.16.1, the first public import after the fixes review) `AssetManagement.isSupported()` returns
false for the native token on query payments and `handleQueryPayment()` no longer has a NATIVE
branch. The patch applies that change to the PoC's ZKPay. The fixes-review commit named in the
report is not in the public repository history, so the link points to the v0.16.1 import.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt.sol](patch/src/test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt.sol);
[test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt_patch.sol](test/63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_emptyEthFromZKPay` (control, original code) | PASS: attacker deposits 0 ETH and withdraws 10 ETH, ZKPay drained |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AssetIsNotSupportedForThisMethod`; nothing withdrawn, no query created; a funded ZKPay keeps its 10 ETH |
| `test_patched_erc20QueryStillCredited` (functionality) | PASS: an ERC20 query of 40 tokens pulls exactly 40 and credits 40 to the escrow; ZKPay still accepts ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed ZKPay. "Go to the fix" stops on the support check that now refuses
the native token, right before the revert.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 63315-c-02-emptying-eth-from-zkpaysol-pashov-audit-group-none-sxt_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
