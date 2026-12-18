# AZTEC `confidentialApprove` signature replay / revocation inversion

The AZTEC `ZkAssetBase.confidentialApprove` lets a note owner sign an EIP-712
`NoteSignature` authorizing (or revoking) a third party to spend a note. In the
vulnerable snapshot the signed struct is **not consumed** — there is no
`signatureLog` — so an old, already-observed approval signature can be **replayed
to overwrite a revocation**, silently restoring a spender's permission without
the owner's consent.

- Real repo: [`AztecProtocol/aztec-v1`](https://github.com/AztecProtocol/aztec-v1)
- Vulnerable contract: `packages/protocol/contracts/ERC1724/base/ZkAssetBase.sol`
- Fixed by commit [`e730bde0`](https://github.com/AztecProtocol/aztec-v1/commit/e730bde00c4719f6295c0a25e7e83619ab8cff65),
  which adds `mapping(bytes32 => bool) public signatureLog;` and
  `require(signatureLog[signatureHash] != true, "signature has already been used")`.
- `src/ERC1724/base/ZkAssetBase.sol` is the real vulnerable source (no
  `signatureLog`); `src/ERC1724/base/ZkAssetBaseFixed.sol` adds exactly the real
  fix. Both are the real audited source; only the `confidentialApprove` guard
  differs.

## Root cause

`confidentialApprove` validates an EIP-712 signature over
`(noteHash, spender, spenderApproval)` and then writes
`confidentialApproved[noteHash][spender] = spenderApproval`. The vulnerable
version keeps **no record that a signature was used**, so any signature the owner
ever produced remains valid forever. An attacker (or the spender) who observed
the owner's original `spenderApproval = true` signature can resubmit it at any
later time — including after the owner has revoked — and the approval is
reinstated.

## The exploit (real ZkAssetBase, real ECDSA signatures)

The PoC deploys the real, unmodified `ZkAssetBase` and drives the real replay:

1. The note owner signs `spenderApproval = true`; a relayer submits it →
   `confidentialApproved[noteHash][spender] = true` (spender may now spend).
2. The note owner signs `spenderApproval = false` (revocation); it is submitted →
   `confidentialApproved[...] = false`.
3. The attacker **replays the owner's original step-1 approval signature** →
   `confidentialApproved[...] = true` again. The revocation is undone.

The registry test additionally deploys the **real fixed** `ZkAssetBaseFixed` and
shows the identical replay reverts with `"signature has already been used"`.

The only mocked component is a minimal ACE note-registry shim that reports the
note as unspent and owned by the signer: a real note can only be created by a
validated zero-knowledge mint/join-split proof (off-chain proving), so the note's
existence is a precondition external to this bug — the replay logic under test is
100% the real audited `ZkAssetBase`/`validateSignature`/EIP-712 code.

```mermaid
sequenceDiagram
    participant Owner as Note owner
    participant Relayer as Relayer / attacker
    participant Asset as ZkAssetBase (real)
    Owner->>Relayer: sign approval (status=true)
    Relayer->>Asset: confidentialApprove(true, sigApprove)
    Asset->>Asset: confidentialApproved = true
    Owner->>Relayer: sign revocation (status=false)
    Relayer->>Asset: confidentialApprove(false, sigRevoke)
    Asset->>Asset: confidentialApproved = false
    Relayer->>Asset: REPLAY confidentialApprove(true, sigApprove)
    Asset->>Asset: no signatureLog -> confidentialApproved = true
    Note over Asset: revoked permission restored without owner consent
```

## Impact

A note owner cannot reliably revoke a spend approval: any previously-signed
approval can be replayed to restore it. This lets a malicious spender (or relayer)
regain spend authorization over the owner's notes after the owner has explicitly
withdrawn it. Severity: **High**.

## Mitigation

Consume signatures: record `keccak256(signature)` in a `signatureLog` mapping and
reject any non-empty signature that has already been used (the real `e730bde0`
fix), and/or add a per-owner nonce to the signed struct.

## Fix

**Consume each signed approval in confidentialApprove so it cannot be replayed.** The patched
`ZkAssetBase` gets a `signatureLog` mapping, appended after the last state variable, and
`confidentialApprove` records every signed approval it accepts there and rejects a second use with
`"signature has already been used"`. Calls without a signature (the owner approving directly as
`msg.sender`) are not logged. Nothing else changes: the external interface and the existing storage
layout stay the same.

```diff
     mapping(bytes32 => mapping(address => bool)) public confidentialApproved;
     mapping(bytes32 => uint256) public metaDataTimeLog;
     mapping(bytes32 => uint256) public noteAccess;
+    mapping(bytes32 => bool) public signatureLog; // FIX: signed approvals already consumed
 
         require(status == 1, "only unspent notes can be approved");
         bytes32 _hashStruct = keccak256(abi.encode(
                 NOTE_SIGNATURE_TYPEHASH, _noteHash, _spender, _spenderApproval));
+        // FIX: a signed approval can be used once. Keyed by the signed EIP-712 digest,
+        // not the signature bytes, so a re-encoded or malleated signature is also caught.
+        if (_signature.length != 0) {
+            bytes32 signatureHash = hashEIP712Message(_hashStruct);
+            require(signatureLog[signatureHash] != true, "signature has already been used");
+            signatureLog[signatureHash] = true;
+        }
 
         validateSignature(_hashStruct, _noteHash, _signature);
-        confidentialApproved[_noteHash][_spender] = _spenderApproval; // @> VULN: no signatureLog — this signed struct can be replayed after the owner revokes.
+        confidentialApproved[_noteHash][_spender] = _spenderApproval;
     }
```

**Why it stops the exploit.** The attack only works because the owner's first approval for
(note, spender, `true`) is still valid after the owner has revoked. With the fix, that approval's
digest goes into `signatureLog` the first time it is used. The owner's revocation is a different
signed message, so it still goes through, but the attacker's replay of the old approval fails the
`require` with `"signature has already been used"`. `run()` reverts as a whole and the spender is
left without approval (`confidentialApproved` is `false`).

**Provenance.** AZTEC fixed the Trail of Bits finding in commit
[e730bde0](https://github.com/AztecProtocol/aztec-v1/commit/e730bde00c4719f6295c0a25e7e83619ab8cff65),
which adds `signatureLog` and this `require`. A later commit,
[a8291912](https://github.com/AztecProtocol/aztec-v1/commit/a8291912705a31c3d7e2a71ba4f2861683211445),
logs only non-empty signatures so the owner's direct call can be repeated. The patch applies both,
with one deviation. AZTEC keyed the log by `keccak256(signature)`, but `recoverSignature` accepts a
65- or 96-byte encoding and does not restrict `s`. The same approval re-encoded (its high-`s` twin,
or padded to 96 bytes) therefore has new bytes and passes the shipped log.
`test_shippedFix_malleatedReplayBypassesLog` shows the high-`s` replay restoring a revoked approval
on [src/ERC1724/base/ZkAssetBaseFixed.sol](src/ERC1724/base/ZkAssetBaseFixed.sol), the shipped fix.
The patch keys the log by the signed EIP-712 digest instead, which every encoding of the same
approval shares. The Trail of Bits report also says `_status` was not part of the signed struct;
in this snapshot it already is (AZTEC added it the day before the fix), so what remains is the
replay.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16739-aztec-confidentialapprove-replay-status.sol](patch/src/test/16739-aztec-confidentialapprove-replay-status.sol);
[test/16739-aztec-confidentialapprove-replay-status_patch.sol](test/16739-aztec-confidentialapprove-replay-status_patch.sol)
runs the same `Exploit` against it, deployed from the Playground's attacker address so its
hard-coded owner signatures match the patched `ZkAssetBase`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_replay_restores_revoked_approval` (control, original code) | PASS: grant, revoke, then the replayed approval sets `confidentialApproved` back to `true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `signature has already been used`; step by step, the revocation sticks and the replay reverts |
| `test_patched_reencodedReplayBlocked` (patched code) | PASS: the high-`s` and 96-byte forms of the old approval are rejected too |
| `test_patched_approvalFlowsStillWork` (functionality) | PASS: signed grants and revocations for two spenders, repeated direct owner approvals, non-owners still rejected |
| `test_shippedFix_malleatedReplayBypassesLog` (AZTEC's shipped fix) | PASS: the exact replay reverts, the high-`s` replay restores the revoked approval |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `ZkAssetBase`. "Go to the fix" stops on the `signatureLog` check that
rejects the replayed approval.

## Reproduce

```bash
cd 16739-aztec-confidentialapprove-replay-status_exp
../_shared/run-poc/run_poc.sh 16739-aztec-confidentialapprove-replay-status_exp -vvvvv
```

`test_vulnerable_replay_restores_revoked_approval` shows the replay restoring the
revoked approval; `test_fixed_rejects_replay` shows the real fix rejecting it.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16739-replay-attack-and-revocation-inversion-on-confidentialapprov.md -->
