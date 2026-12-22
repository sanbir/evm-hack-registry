# Resolv: transferFee() uses safeTransferFrom instead of safeTransfer

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 62187 -->

## Root cause

transferFee() uses safeTransferFrom to move the contract's own tokens (no self-allowance) instead of safeTransfer, so every fee withdrawal reverts and 100e18 of protocol fees are permanently stuck.

```solidity
        uint256 feeToTransfer = accumulatedFee;
        accumulatedFee = 0;
        token.safeTransferFrom(address(this), msg.sender, feeToTransfer); // @> VULN (this line)
```

## Why it's exploitable here

transferFee() uses safeTransferFrom to move the contract's own tokens (no self-allowance) instead of safeTransfer, so every fee withdrawal reverts and 100e18 of protocol fees are permanently stuck.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Vulnerable line"]
  S3["Step"]
  S4["Step"]
  H["transferFee() uses safeTransferFrom to move the contract's o"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L37** — Step: Executes `string public name = 'USDC';`
2. **L40** — Step: Executes `mapping(address => uint256) public balanceOf;`
3. **L75** — Vulnerable line: Executes `token.safeTransferFrom(address(this), msg.sender, feeToTransfer);`
4. **L83** — Step: Executes `contract Exploit {`
5. **L84** — Step: Executes `address internal constant SINK = 0x000000000000000000000000000000000000D00d;`
6. **L85** — Step: Executes `uint256 internal constant FEE = 100e18;`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Send the contract's own fee tokens with safeTransfer.** `transferFee` now calls
`token.safeTransfer(msg.sender, feeToTransfer)` instead of
`token.safeTransferFrom(address(this), msg.sender, feeToTransfer)`. That is the only change: the
storage layout, the interface and the `onlyRole` check are as before.

```diff
     function transferFee() external onlyRole {
         uint256 feeToTransfer = accumulatedFee;
         accumulatedFee = 0;
-        token.safeTransferFrom(address(this), msg.sender, feeToTransfer); // @> VULN: uses safeTransferFrom to move the contract's OWN tokens (needs a self-allowance it never grants) instead of safeTransfer, so this always reverts and fees are stuck
+        token.safeTransfer(msg.sender, feeToTransfer); // FIX: the contract sends its own tokens with safeTransfer (no allowance needed)
     }
```

**Why it stops the exploit.** The harm is the withdrawal that always reverts: `transferFrom` checks
`allowance[TheCounter][TheCounter]`, which is never set, so the 100e18 of accrued fees stay in
`TheCounter`. With the fix the contract sends its own balance with `transfer`, which needs no
allowance, and the admin receives the 100e18. The run's check that the withdrawal reverted
(`require(transferFeeReverts, ...)`) now reverts with `transferFee unexpectedly succeeded`, the whole
run is rolled back and the sink holds 0 USDC. Re-running the same state after the revert, the admin
withdraws the 100e18 and `TheCounter` keeps 0.

**Provenance.** Pashov Audit Group's recommendation for H-01 in the
[Resolv security review (2024-12-09)](https://github.com/pashov/audits/blob/master/team/md/Resolv-security-review_2024-12-09.md):
replace `safeTransferFrom(address(this), msg.sender, feeToTransfer)` with
`safeTransfer(msg.sender, feeToTransfer)`. The finding is marked Resolved and the report names a
fixes-review commit in `resolv-im/resolv-contracts`, but that repository is not public, so the
shipped code could not be checked. The patch applies the recommended change at the same line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au.sol](patch/src/test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au.sol);
[test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au_patch.sol](test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_transferFeeReverts_feesStuck` (control, original code) | PASS: `transferFee()` reverts, 100e18 stuck in `TheCounter` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `transferFee unexpectedly succeeded`; 0 USDC at the sink; the admin then withdraws the 100e18 and `TheCounter` keeps 0 |
| `test_patched_transferFeePaysAdmin` (functionality) | PASS: a non-admin is rejected; the admin receives exactly the 40e18 accrued fee while the other 110e18 stays; a second call pays nothing; no self-allowance is used |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the `safeTransfer` call that now
pays the admin.
