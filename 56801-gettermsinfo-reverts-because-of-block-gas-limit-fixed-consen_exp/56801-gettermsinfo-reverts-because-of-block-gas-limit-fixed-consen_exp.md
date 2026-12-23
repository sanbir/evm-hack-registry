# MetaMask MultiTokenPeriodEnforcer: `getTermsInfo` scans every record and the late token cannot be redeemed

> **Vulnerability classes:** vuln/dos/gas-limit · vuln/dos/frozen-funds

> **Reproduction:** cheatcode-free local synthetic. `getTermsInfo` is the audited loop. Full trace: [output.txt](output.txt). PoC: [test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_exp.sol](test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/staking` · `sector/wallet` · `severity/high` · ConsenSys MetaMask Delegation Framework, April 2025

## Key info

| | |
|---|---|
| **Protocol** | MetaMask Delegation Framework |
| **Finding** | ConsenSys Diligence, AuditVault 56801, high |
| **Vulnerable code** | `MultiTokenPeriodEnforcer.getTermsInfo` |
| **Harm** | 1000 DGT stays locked. The same gas cap redeems a one-record list and reverts on record 200 |
| **Chain** | local synthetic |

## TL;DR

`getTermsInfo` walks a packed `bytes` array in steps of 116 bytes until it finds the token. There is no index. A one-record call costs 3504 gas. The same token at record 200 of 200 costs 199182 gas. Inside a gas cap of `gasFirst + 45000` — the gas a heavy `redeemDelegations` would have left — the early redeem pays 100 DGT and the late redeem reverts. 1000 DGT remains on the enforcer.

The fixed function takes `_tokenIndex` and reads one record. Redeeming record 199 moves the 1000 DGT and uses well under 200000 gas.

## The vulnerable code

```solidity
for (uint256 offset_ = 0; offset_ < termsLength_;) {
    // @> VULN: every record is scanned, so a token at the end blows the remaining gas
    address token_ = address(bytes20(_terms[offset_:offset_ + 20]));
    if (token_ == _token) {
        // decode periodAmount, periodDuration, startDate and return
    }
    unchecked { offset_ += 116; }
}
```

## Diagrams

```mermaid
flowchart TD
    A["Terms hold 200 records of 116 bytes"] --> B["Token sits at the last record"]
    B --> C["One-record scan costs 3504 gas"]
    C --> D["Full scan costs 199182 gas"]
    D --> E["Cap is gasFirst plus 45000"]
    E --> F["Early redeem pays 100 DGT"]
    F --> G["Late redeem reverts and 1000 DGT stays"]
```

## Fix

**Look up each terms record by index instead of scanning.** `getTermsInfo` takes `_tokenIndex` and reads that one 116-byte record. `redeem` takes the same index and checks that the token at that slot matches. Storage layout is unchanged (`token` remains the only state). This is the fix MetaMask shipped ([delegation-framework commit 49b57f4](https://github.com/MetaMask/delegation-framework/commit/49b57f4a55f10d83fe9b1a990a0dd52cced186c8), [PR 100](https://github.com/MetaMask/delegation-framework/pull/100)).

```diff
-    function getTermsInfo(bytes calldata _terms, address _token)
+    function getTermsInfo(bytes calldata _terms, uint256 _tokenIndex)
         public
         pure
-        returns (uint256 periodAmount_, uint256 periodDuration_, uint256 startDate_)
+        returns (address token_, uint256 periodAmount_, uint256 periodDuration_, uint256 startDate_)
     {
         uint256 termsLength_ = _terms.length;
         require(termsLength_ != 0 && termsLength_ % 116 == 0, "MultiTokenPeriodEnforcer:invalid-terms-length");
-        for (uint256 offset_ = 0; offset_ < termsLength_;) {
-            // @> VULN: every record is scanned, so a token at the end blows the remaining gas
-            address token_ = address(bytes20(_terms[offset_:offset_ + 20]));
-            if (token_ == _token) {
-                periodAmount_ = uint256(bytes32(_terms[offset_ + 20:offset_ + 52]));
-                periodDuration_ = uint256(bytes32(_terms[offset_ + 52:offset_ + 84]));
-                startDate_ = uint256(bytes32(_terms[offset_ + 84:offset_ + 116]));
-                return (periodAmount_, periodDuration_, startDate_);
-            }
-            unchecked {
-                offset_ += 116;
-            }
-        }
-        revert("MultiTokenPeriodEnforcer:token-config-not-found");
+        // FIX: read the record at _tokenIndex instead of scanning every 116-byte entry
+        uint256 numConfigs_ = termsLength_ / 116;
+        require(_tokenIndex < numConfigs_, "MultiTokenPeriodEnforcer:invalid-token-index");
+        uint256 offset_ = _tokenIndex * 116;
+        token_ = address(bytes20(_terms[offset_:offset_ + 20]));
+        periodAmount_ = uint256(bytes32(_terms[offset_ + 20:offset_ + 52]));
+        periodDuration_ = uint256(bytes32(_terms[offset_ + 52:offset_ + 84]));
+        startDate_ = uint256(bytes32(_terms[offset_ + 84:offset_ + 116]));
     }
 
-    function redeem(bytes calldata terms, address token_, address to) external {
-        (uint256 periodAmount_,,) = getTermsInfo(terms, token_);
+    function redeem(bytes calldata terms, address token_, address to, uint256 _tokenIndex) external {
+        (address configured_, uint256 periodAmount_,,) = getTermsInfo(terms, _tokenIndex);
+        require(configured_ == token_, "MultiTokenPeriodEnforcer:token-mismatch");
         Mini(token_).transfer(to, periodAmount_);
     }
```

**Why it stops the exploit.** The PoC prices both lists and then redeems both under the same `cap` (`gasFirst + 45000`). In the original, the token at record 200 is found only after slicing the 199 records before it, so the late redeem runs out of gas inside `cap` and 1000 DGT stays locked. With the fix, the same calls pass the index (0 for the one-record list, 199 for the long list) and `getTermsInfo` reads that single record, so the lookup costs the same wherever the token sits. In the patched Foundry run, `cap` is 48339, both redeems succeed (`earlyOk` 1, `lateOk` 1), the receiver gets 1100 DGT, and `lockedLeft` is 0.

**Provenance.** ConsenSys recommended an index parameter. MetaMask shipped that change: `getTermsInfo(bytes,uint256)` reads one record and returns the token, and the hook takes the index in `_args` and checks `token-mismatch`. This PoC's `redeem` is the stand-in for that hook, so it takes `_tokenIndex` and the same check. The old `(bytes,address)` selectors no longer exist, so the patched `Exploit` makes the same four calls in the same order under the same gas cap through the indexed API; that is the only change to it. The file's existing `MultiTokenPeriodEnforcerFixed` control contract is unchanged. The rest of the protocol commit (allowance hash keys, duplicate-token accounting) is outside this model.

**Verified with Foundry.** The patched copy is [patch/src/test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen.sol](patch/src/test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen.sol); [test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_patch.sol](test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_patch.sol) runs that file's `Exploit` (same calls, indexed API) against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_late_token_stays_locked` (control, original code) | PASS: gasFirst 3504, gasLast 199182, cap 48504; 1000 DGT stays locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: gasFirst 3339, cap 48339; `earlyOk` 1, `lateOk` 1, receiver gets 1100 DGT, 0 DGT left in the enforcer |
| `test_patched_indexedRedeemStillWorks` (functionality) | PASS: on two 200-record lists, redeem needs at least 32246 gas inside the enforcer at index 0 and the same 32246 at index 199 (under the 48339 cap); index 199 pays 1000 DGT; bad index and token mismatch revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops in the patched `getTermsInfo` during the late redeem, where index 199 is checked and that one record is read instead of walking the list.
