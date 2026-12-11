# Onemind FeePayer: ignored call success sticks the mint fee

> **Vulnerability classes:** vuln/dependency/unchecked-return-value
>
> **Reproduction:** faithful local reproduction of AuditVault 57634. `handleMintFee` forwards ETH with `call` and does not require the success flag.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow.md -->
<!-- date: 2022-10 -->

## Root cause

`FeePayer.handleMintFee` sends `msg.value` to the fee receiver and ignores the boolean returned by `call`. A reverting receiver does not revert the mint, and the ETH remains on FeePayer.

```solidity
// @> VULN: call() success is ignored, so a failed ETH transfer does not revert
(bool ok,) = address(feeReceiver).call{value: msg.value}("");
mintCount += 1;
```

## Attack path

```mermaid
flowchart TD
    A["Caller sends 1 ETH to handleMintFee"] --> B["Fee receiver reverts inside call"]
    B --> C["Success flag is ignored"]
    C --> D["mintCount still increments"]
    D --> E["1 ETH remains on FeePayer"]
```

## Impact

The mint completes and 1 ETH is stuck in FeePayer. The receiver's balance stays 0. The fixed function requires `ok`, so the same call reverts and no ETH remains on the contract.

## Fix

**Require the fee call to succeed in handleMintFee.** `handleMintFee` checks the success flag of
the `call()` that forwards `msg.value` to the fee receiver and reverts with `fee transfer` when it
is false. That is the only change: the storage layout, the interface and the rest of the function
are as before.

```diff
     function handleMintFee() external payable {
-        // @> VULN: call() success is ignored, so a failed ETH transfer does not revert
         (bool ok,) = address(feeReceiver).call{value: msg.value}("");
+        if (!ok) revert("fee transfer"); // FIX: a failed fee transfer reverts the mint, so no ETH stays here
         mintCount += 1;
         if (!ok) stuckRecorded = msg.value;
     }
```

**Why it stops the exploit.** The harm needs the mint to complete after the receiver rejected the
1 ETH. With the fix, the failed call reverts `handleMintFee`, and with it `run()`: `mintCount`
stays 0, FeePayer holds 0 ETH, the receiver 0 ETH, and the 1 ETH goes back to the caller. The
`if (!ok)` bookkeeping line below the check can no longer be reached with `ok == false`.

**Provenance.** Zokyo's recommendation: validate that the returned value of `call()` is true. The
[report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-10-18-Onemind.md)'s
re-audit comment marks the finding resolved ("the returned value of call() is checked now") but
links no fix commit, and Onemind's code is not public, so the patch implements the recommendation.
`if (!ok) revert("fee transfer")` is the same check as `require(ok, "fee transfer")` (the PoC's
`FeePayerFixed` model); the if/revert form keeps its own line in the via-IR source map, so the
Playground can stop on it. The report also covers a second case, ETH kept when
`mintFeeInfo()` fails (resolved by requiring `msg.value == 0`); this PoC does not model it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow.sol](patch/src/test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow.sol);
[test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow_patch.sol](test/57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_failed_eth_transfer_sticks_fee` (control, original code) | PASS: mint completes, 1 ETH stuck on FeePayer, receiver holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee transfer`; FeePayer holds 0 ETH, `mintCount` 0, the caller keeps the 1 ETH |
| `test_patched_feeForwardedAndMintCounted` (functionality) | PASS: with a receiver that accepts ETH, three mints (1, 0.5 and 0 ETH) forward 1.5 ETH, `mintCount` 3, nothing stays on FeePayer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed FeePayer. "Go to the fix" stops on the check that reverts the mint.

## PoC

```bash
cd 57634-eth-can-get-stuck-on-the-contract-zokyo-none-onemind-markdow_exp
forge test -vv
```

## Sources

- AuditVault finding 57634
- Zokyo, Onemind, 2022-10-18: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-10-18-Onemind.md
