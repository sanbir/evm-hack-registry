# Chakra: a callback digest without from_chain marks the escrow Failed and locks 10 CKR

> **Vulnerability classes:** `vuln/bridge/missing-validation` · `vuln/auth/signature-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 CKR stuck in the settlement |
| **Vulnerable contract** | `Settlement.receive_cross_chain_callback` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Validator digest omits `from_chain`, so a bad chain stores Failed |

## TL;DR

`verifySignature` hashes `txid`, `from_handler`, `to_handler`, and `status`. It does not hash `from_chain`. One commitment therefore verifies for every chain string. A callback with `from_chain` set to `evil` passes verification, the handler returns false, and the tx is stored as Failed. The retry with `ethereum` reverts. The 10 CKR escrow is not paid to the user. The control puts `from_chain` in the digest and a signature over `ethereum` releases the 10 CKR.

## Background

Code4rena's August 2024 Chakra contest, finding H-14 by MrPotatoMagic. `receive_cross_chain_callback` is permissionless. The handler's `is_valid_handler` accepts only the chain string `ethereum` with handler id 42. A false return from the handler writes `CrossChainMsgStatus.Failed`. The judge kept the issue at high because the final callback leg of every tx can be forced into that state. This model runs on one chain: the bug is the local callback, not a second execution environment.

## The vulnerable code

```solidity
bytes32 message_hash = keccak256(abi.encodePacked(txid, from_handler, to_handler, status));
require(signatureVerifier.verify(message_hash, signatures, sign_type), "Invalid signature");

if (is_valid_handler(from_chain, from_handler) == false) {
    return false;
}

if (Handler(to_handler).receive_cross_chain_callback(...)) {
    create_cross_txs[txid].status = status;
} else {
    // @> VULN: from_chain was not signed, so a forged chain stores Failed and the escrow cannot be retried
    create_cross_txs[txid].status = CrossChainMsgStatus.Failed;
}
```

viaIR folds the Failed store into the `if` at the handler call. The playground anchors that branch.

## Root cause

The commitment is identical for `evil` and `ethereum`. The handler still rejects the unknown chain, and the settlement treats that rejection as a permanent failure instead of leaving the tx Pending.

## Preconditions

- Tx 7 is Pending with 10 CKR escrowed for the user.
- The caller can submit the digest of `(txid, from_handler, to_handler, Success)`. Because `from_chain` is not in that digest, the evil chain verifies.
- `is_valid_handler` is true only for `ethereum`.

## Attack walkthrough

1. 10 CKR is escrowed for tx 7. Status is Pending.
2. The attacker builds the digest without a chain string.
3. `receive_cross_chain_callback` is called with `from_chain = "evil"` and that commitment.
4. Verification passes. The handler returns false.
5. The branch stores Failed.
6. The same commitment with `ethereum` reverts on `AlreadySettled`.
7. The settlement still holds 10 CKR. The user holds 0.

## Diagrams

```mermaid
flowchart TD
    A["10 CKR is escrowed and status is Pending"] --> B["Digest omits from_chain"]
    B --> C["Callback uses from_chain evil"]
    C --> D["Verification still passes"]
    D --> E["Handler returns false"]
    E --> F["VULN stores Failed"]
    F --> G["Retry with ethereum reverts"]
    G --> H["10 CKR stays escrowed and the user has 0"]
    B --> I["Control hashes from_chain"]
    I --> J["A signature over ethereum releases the 10 CKR"]
```

## Impact

The user's 10 CKR is locked in the settlement. A correct chain string cannot complete the callback after the status is Failed. The control releases the 10 CKR to the user and leaves the settlement empty.

## Remediation

Include `from_chain` in the signed digest, and do not overwrite a Pending tx with Failed when the only failure is an unexpected chain string.

## Fix

**Sign from_chain in the callback digest.** `receive_cross_chain_callback` passes `from_chain` to
`verifySignature`, which hashes it together with `txid`, `from_handler`, `to_handler` and `status`.
Nothing else changes: the storage layout, the external interface and the code of
`processCrossChainCallback`, Failed branch included, are as before (only its VULN comment is replaced).

```diff
     ) external {
-        verifySignature(txid, from_handler, to_handler, status, sign_type, signatures);
+        verifySignature(txid, from_chain, from_handler, to_handler, status, sign_type, signatures); // FIX: pass from_chain
         processCrossChainCallback(txid, from_chain, from_handler, to_handler, status, sign_type, signatures);
     }
 
     function verifySignature(
         uint256 txid,
+        string memory from_chain, // FIX: from_chain is part of the signed message
         uint256 from_handler,
         address to_handler,
         CrossChainMsgStatus status,
         uint8 sign_type,
         bytes calldata signatures
     ) internal view {
-        bytes32 message_hash = keccak256(abi.encodePacked(txid, from_handler, to_handler, status));
+        bytes32 message_hash = keccak256(abi.encodePacked(txid, from_chain, from_handler, to_handler, status)); // FIX: bind from_chain
         require(signatureVerifier.verify(message_hash, signatures, sign_type), "Invalid signature");
     }
```

**Why it stops the exploit.** The attack reuses a validator commitment that covers no chain string
and submits it with `from_chain = "evil"`. With the fix the settlement hashes `"evil"` into the
digest, so it no longer matches the commitment and the call reverts with `Invalid signature` before
the handler runs. The tx is never stored as Failed: in the replay `run()` reverts, and in the
step-by-step test the tx stays Pending and the callback over `ethereum` pays the user 10 CKR,
leaving the settlement empty.

**Provenance.** Code4rena's recommendation
([issue #11](https://github.com/code-423n4/2024-08-chakra-findings/issues/11)). Chakra disputed the
finding, arguing that `txid` already makes each signature unique. No fix commit was found, and the
judge kept the finding at High. The recommendation's sample diff puts `from_chain` in place of
`from_handler` in the hash and is missing a comma. The patch keeps `from_handler` and adds
`from_chain`, in the same field order the PoC's `SettlementFixed` control signs. The second half of
the Remediation above (do not overwrite Pending with Failed) is not applied: once `from_chain` is
signed, a forged chain no longer reaches that branch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac.sol](patch/src/test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac.sol).
[test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac_patch.sol](test/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac_patch.sol)
runs the same `Exploit` against it.

```bash
cd 49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_forged_chain_locks_10_tokens` (control, original code) | PASS: status Failed, the `ethereum` retry reverts, 10 CKR stuck in the settlement, user 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Invalid signature`; tx 7 not Failed, 0 CKR left in the settlement |
| `test_patched_forgedChainRejectedAndEscrowReleases` (attack steps, then the honest callback) | PASS: the `evil` callback reverts with both the old and the new commitment, tx 7 stays Pending, the `ethereum` callback pays the user 10 CKR |
| `test_patched_signedCallbackCannotBeRedirected` (ECDSA validator) | PASS: a front-run with the validator's signature and `evil` reverts, the `ethereum` submission pays 10 CKR, a second callback reverts `AlreadySettled` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed settlement. "Go to the fix" stops on the digest that now includes
`from_chain`, one step before the `Invalid signature` revert.

## How to reproduce

```bash
cd 49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac_exp
forge test -vv
```

`test_exploit_forged_chain_locks_10_tokens` asserts Failed, a reverted retry, and 10 CKR still escrowed. `test_control_signing_from_chain_releases_the_escrow` signs the digest that includes `ethereum` and asserts the user receives 10 CKR. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49147-h-14-malicious-actors-can-manipulate-the-cross-chain-callbac.md
- Code4rena report: https://code4rena.com/reports/2024-08-chakra
