# Aligned Layer: public signature check lets anyone zero a prepaid balance

> **Vulnerability classes:** `vuln/access-control` · `vuln/auth` · `vuln/input-validation` · `vuln/dos`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38363-public-visibility-on-checkmerklerootandverifysignatures-allo.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | **500 ETH** prepaid balance zeroed (user balance 500 ether → 0). The ether stays in the payment contract and is no longer withdrawable |
| **Vulnerable contract** | `BatcherPaymentService.checkMerkleRootAndVerifySignatures` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | public balance debit with an unsigned fee |

## TL;DR

`createNewTask` is `onlyBatcher` and computes `feePerProof` from gas. `checkMerkleRootAndVerifySignatures` is public and takes `feePerProof` from the caller. The user signs `keccak256(abi.encodePacked(leaf, nonce))`, which does not include the fee. A permissionless caller replays that signature with `feePerProof` equal to the 500 ETH prepaid balance. The balance becomes 0, the nonce becomes 1, and the batcher's later task reverts.

## The vulnerable code

```solidity
function checkMerkleRootAndVerifySignatures(
    bytes32[] calldata leaves,
    bytes32 batchMerkleRoot,
    SignatureData[] calldata signatures,
    uint256 feePerProof
) public virtual { // @> VULN: no onlyBatcher; feePerProof is a free argument
    _checkMerkleRootAndVerifySignatures(leaves, batchMerkleRoot, signatures, feePerProof);
}

bytes32 noncedHash = keccak256(abi.encodePacked(hash, signatureData.nonce));
require(user_data.nonce == signatureData.nonce, "Invalid Nonce");
user_data.nonce++;
user_data.balance -= feePerProof; // @> VULN: caller-chosen feePerProof drains the signer
```

The production fix made the function private (Aligned Layer PR 801). The control contract keeps the same body behind `onlyBatcher`. An authorized 1 ETH fee leaves 499 ETH. It does not hit 0.

## Root cause

Signature verification and the balance debit live in a public function. The signed payload does not bind `feePerProof`, and nothing checks `msg.sender`.

## Preconditions

- A user has a prepaid balance (here, 500 ETH).
- The caller has a valid signature over `(leaf, nonce)` for that user. That signature is what the batcher would submit in `createNewTask`.

## Attack walkthrough

1. Recover the signer from `keccak256(leaf, nonce)`. The fee is not in the hash.
2. Credit that signer 500 ETH.
3. Call the public check with `feePerProof = 500 ETH` and the same signature.
4. The nonce increments and the balance becomes 0. The 500 ETH remains in the contract.
5. Reusing the signature reverts with `Invalid Nonce`.

## Diagrams

```mermaid
flowchart TD
    A["Signer prepaid 500 ETH"] --> B["Signature is keccak256 of leaf and nonce"]
    B --> C["Public checkMerkleRootAndVerifySignatures feePerProof = 500 ETH"]
    C --> D["VULN: no onlyBatcher and the fee is not signed"]
    D --> E["Nonce becomes 1 and balance becomes 0"]
    E --> F["500 ETH stays in the contract and the batcher task reverts"]
```

## Impact

The signer loses the entire prepaid balance. In this PoC that is 500 ETH: `user_balances` is 0 and the contract still holds 500 ETH. The burned nonce also blocks the legitimate `createNewTask` that carried the same signature.

## Remediation

Make `checkMerkleRootAndVerifySignatures` private, as in PR 801, and only call it from `onlyBatcher` `createNewTask`. Bind `feePerProof` into the signed hash.

## Fix

**Let only the batcher run the signature check that debits user balances.** `checkMerkleRootAndVerifySignatures`
gets the `onlyBatcher` modifier that `createNewTask` already uses. The function body, the signed digest, the
storage layout and the external interface are unchanged. This has the effect of the fix Aligned Layer shipped
([PR 801](https://github.com/yetanotherco/aligned_layer/pull/801)), which made the check private so that only the
`onlyBatcher` `createNewTask` can reach it.

```diff
-    // @> VULN: public, no onlyBatcher. feePerProof is a caller argument, not signed.
+    // FIX: only the batcher can reach the signature check and balance debit.
     function checkMerkleRootAndVerifySignatures(
         bytes32[] calldata leaves,
         bytes32 batchMerkleRoot,
         SignatureData[] calldata signatures,
         uint256 feePerProof
-    ) public virtual { // @> VULN: no onlyBatcher; feePerProof is a free argument
+    ) public virtual onlyBatcher { // FIX: same gate as createNewTask
         _checkMerkleRootAndVerifySignatures(leaves, batchMerkleRoot, signatures, feePerProof);
     }
```

**Why it stops the exploit.** The attack needs an outside caller to submit the user's signature with a
`feePerProof` it picks. With the fix, the call from `Exploit` fails the `msg.sender == batcher` check and reverts
with "Only Batcher can call this function" before any signature is verified. The user's 500 ETH balance is not
debited and the nonce stays at 0, so the batcher's own submission of the same signature still goes through. In the
PoC the revert unwinds the whole `run()`, and the 500 ETH stays with the caller.

**Provenance.** ConsenSys Diligence recommended changing the function's visibility and adding argument checks.
Aligned Layer's PR 801 (merged 2024-08-19) renamed the function to `_checkMerkleRootAndVerifySignatures` and made it
`private`. Since then the only path to the balance debit is `createNewTask`, which is `onlyBatcher` and
`whenNotPaused`. This reduction has no `createNewTask`, and its control contract `BatcherPaymentServiceFixed`
overrides the public entry point, so the function cannot be removed without changing that contract. The patch
therefore applies the same effect in place: only the batcher can call it. As in the shipped fix, `feePerProof` is
still not bound into the signed hash. The batcher is trusted to set the fee, as it is in `createNewTask`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo.sol](patch/src/test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo.sol);
[test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo_patch.sol](test/38363-public-visibility-on-checkmerklerootandverifysignatures-allo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_publicCallZerosPrepaidBalance` (control, original code) | PASS: user balance 500 ETH → 0, nonce burned, 500 ETH stuck in the service |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts "Only Batcher can call this function"; no service or drained marker is left, the caller keeps its 500 ETH |
| `test_patched_outsiderCannotDebitSigner` | PASS: an outside account replaying the signature with a 500 ETH fee is rejected; balance stays 500 ETH, nonce stays 0 |
| `test_patched_batcherChargesFee` | PASS: the batcher submits the signature with a 1 ETH fee, leaving 499 ETH and nonce 1; a replay reverts "Invalid Nonce" |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `onlyBatcher` check, which now reverts.

## How to reproduce

```bash
cd 38363-public-visibility-on-checkmerklerootandverifysignatures-allo_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38363-public-visibility-on-checkmerklerootandverifysignatures-allo.md
- Consensys Diligence, Aligned Layer, August 2024: https://consensys.net/diligence/audits/2024/08/aligned-layer/
- Fix: https://github.com/yetanotherco/aligned_layer/pull/801
