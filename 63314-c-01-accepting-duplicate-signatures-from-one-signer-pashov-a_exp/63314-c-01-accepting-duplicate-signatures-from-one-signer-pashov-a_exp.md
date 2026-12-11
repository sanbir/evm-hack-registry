# SXT — [C-01] Accepting duplicate signatures from one signer

> **Vulnerability classes:** broken-logic · role-bypass · bridge-validator-threshold

> **Reproduction:** self-contained Foundry PoC, forge-std only.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a.md -->
<!-- date: 2025-03 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `platform/pashov` · `broken-logic` · `role-bypass` · `bridge-validator-threshold`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — single attestor meets multi-sig threshold via replayed signature |
| **Protocol** | SXT SubstrateSignatureValidator |
| **Vulnerable code** | `validateMessage` increments count without signer dedup |
| **Bug class** | Missing signature uniqueness check |
| **Finding** | Pashov · SXT 2025-03-31 · #63314 |

---

## TL;DR

Threshold = 2. Attacker submits the same valid `(v,r,s)` twice. Both recover to one attestor; both count. `validateMessage` returns true.

## The vulnerable code

```solidity
if (attestorIndex < attestorsLength && _attestors[attestorIndex] == recoveredAddress) {
    ++validSignaturesCount; // @> VULN no dedup
}
// FIX: skip if signer already counted
```

## Diagrams

```mermaid
flowchart LR
    S1["sig of attestor A"] --> V["validateMessage"]
    S1b["same sig again"] --> V
    V --> T["validCount equals 2"]
    T --> OK["threshold met"]
```

## Impact

Forged multi-attestor consensus from one honest signature → bridge/message validation bypass.

## Fix

**Walk the sorted attestor list forward and consume each matched attestor.** After counting a
signature, `validateMessage` moves `attestorIndex` past the matched attestor, and the scan no
longer restarts at attestor 0 for each signature. Each attestor can be counted at most once, so
signatures must arrive sorted by signer. This is the code in SXT's deployed
[SubstrateSignatureValidator](https://etherscan.io/address/0xe9230d22ccff84362fa1a11e5989314a5df04a9f#code).
Storage, the constructor and the interface are unchanged.

```diff
             address recoveredAddress = ecrecover(message, v[i], r[i], s[i]);
 
-            // Reset scan if unsorted/dup submissions break monotonic walk
-            attestorIndex = 0;
+            // FIX: no reset. Keep walking forward from the last matched attestor; signatures
+            // must be sorted by signer, as in the deployed SubstrateSignatureValidator.
             while (attestorIndex < attestorsLength && _attestors[attestorIndex] < recoveredAddress) {
                 ++attestorIndex;
             }
 
             if (attestorIndex < attestorsLength && _attestors[attestorIndex] == recoveredAddress) {
-                ++validSignaturesCount; // @> VULN: no dedup — same signer counted multiple times toward threshold
-                // FIX: mark seen[recovered] and skip if already counted
+                ++validSignaturesCount;
+                ++attestorIndex; // FIX: consume this attestor so the same signer cannot be counted again
             }
```

**Why it stops the exploit.** The attack sends one attestor's `(v, r, s)` twice. The first copy
is counted (1 of 2) and the attestor is consumed. The second copy recovers to the same address,
but the attestor at `attestorIndex` is no longer that signer, so it is not counted.
`validateMessage` returns `false`, and the run's own `require(accepted, …)` reverts with
`duplicate sigs must pass threshold (bug)`. Signatures from two different attestors, sent in
ascending signer order, still meet threshold 2.

**Provenance.** Pashov recommended a memory array of signers already counted. The fix-review
commit named in the report (`sxt-node-op-contracts` `2a44833`) is not publicly reachable, but
the SubstrateSignatureValidator that SXT's mainnet Staking contract
([0x93d1…a185](https://etherscan.io/address/0x93d176dd54ff38b08f33b4fc62573ec80f1da185#code))
reads from `SUBSTRATE_SIGNATURE_VALIDATOR_ADDRESS` is verified and has exactly this
`++attestorIndex;` after `++validSignaturesCount;`. The patch applies that shipped fix. This
PoC's reduction had also added a per-signature `attestorIndex = 0;` reset that neither the audited
code (as quoted in the finding) nor the deployed code has. With that reset the shipped one-line
fix would not stop duplicates, so the patch removes the reset as well.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a.sol](patch/src/test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a.sol);
[test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a_patch.sol](test/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: one attestor's signature sent twice meets threshold 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `duplicate sigs must pass threshold (bug)`; `validateMessage` returns `false` for the duplicated signature; `accepted` stays `false` |
| `test_patched_distinctAttestorsMeetThreshold` (functionality) | PASS: two distinct attestors in signer order meet threshold 2; one signature fails threshold 2 and passes threshold 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed validator. "Go to the fix" stops on the line that consumes the
attestor after its first signature is counted.

## Sources

- [AuditVault #63314](https://github.com/Auditware/AuditVault/blob/main/findings/63314-c-01-accepting-duplicate-signatures-from-one-signer-pashov-a.md)
- [Pashov SXT review 2025-03-31](https://github.com/pashov/audits/blob/master/team/md/SXT-security-review_2025-03-31.md)
