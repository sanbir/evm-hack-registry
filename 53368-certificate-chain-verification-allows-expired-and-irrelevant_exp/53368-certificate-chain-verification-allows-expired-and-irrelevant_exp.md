# Automata DCAP: an expired CRL still releases a 5 token attestation bounty

> **Vulnerability classes:** `vuln/logic/missing-validation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53368-certificate-chain-verification-allows-expired-and-irrelevant.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 tokens paid to a caller whose platform certificate serial is 0xDEAD |
| **Vulnerable contract** | `PccsRouter._getPcsAttestationData` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | A CRL is accepted whenever the byte string is nonempty |

## TL;DR

Certificate verification loads a CRL and treats it as valid if `ret.length > 0`. It does not check expiry or that the CRL belongs to the current issuer certificate. The stored platform CRL expired at timestamp 0 and lists serials 1 and 2, not 0xDEAD. Intel's published revocation is 0xDEAD. `verifyCertChain` still returns true, and the escrow pays its 5 token bounty. A router that reverts on an expired CRL leaves the 5 tokens in place.

## Background

Trail of Bits, February 2025, Automata DCAP attestation and on-chain PCCS. `X509ChainBase.verifyCertChain` pulls CRLs through `PCCSRouter.getCrl`. `upsertPcsCertificates` replaces a certificate and does not delete the old CRL.

## The vulnerable code

```solidity
ret = pcsDao.getAttestedData(pcsDao.PCS_KEY(ca, crl));
// @> VULN: a CRL is accepted whenever the bytes are nonempty; expiry and issuer are never checked
valid = ret.length > 0;
```

The platform CRL is `abi.encode(1, 2)` with `crlExpiry` 0. `block.timestamp` is 1, so the list is already expired. Serial 0xDEAD is not in those bytes, so `serialNumberIsRevoked` is false and the chain returns true.

## Root cause

`_getPcsAttestationData` only checks that the stored bytes are nonempty. Expiry, issuer identity, and the current published revocation are ignored. Upserting a certificate does not replace the CRL.

## Preconditions

- A nonempty platform CRL is stored, expired, and does not contain serial 0xDEAD.
- The published revocation for that CA is 0xDEAD.
- An escrow pays its balance to any caller whose `verifyCertChain` returns true.

## Attack walkthrough

1. `upsertPcsCertificates` writes a new platform certificate and leaves the old CRL.
2. The CRL expiry is 0, which is before this block's timestamp.
3. Serial 0xDEAD is absent from the stored list.
4. `verifyCertChain` loads that CRL, sees nonempty bytes, and returns true.
5. The escrow transfers 5 tokens to the caller and ends empty.
6. The fixed router reverts because the CRL is expired, so the bounty stays.

## Diagrams

```mermaid
flowchart TD
    A["Stored platform CRL lists serials 1 and 2 and is already expired"] --> B["Upsert replaces the certificate and keeps the CRL"]
    B --> C["verifyCertChain loads the CRL for serial 0xDEAD"]
    C --> D["VULN valid is set from a nonempty byte length"]
    D --> E["Chain returns true and the escrow pays 5 tokens"]
    C --> F["Control reverts because the CRL expiry has passed"]
    F --> G["Control leaves the 5 tokens in the escrow"]
```

## Impact

A revoked platform certificate is accepted. The caller collects the 5 token bounty that a current CRL would have blocked. Any later gate that trusts `verifyCertChain` grants the same privilege.

## Remediation

Reject a CRL whose expiry is before `block.timestamp`, and require the CRL's issuer to match the certificate currently stored for that CA. Include the published revocation serial before returning success.

## Fix

**Reject a CRL whose expiry is before `block.timestamp`.** `_getPcsAttestationData` still requires nonempty bytes, then reads `pcsDao.crlExpiry(ca)` and reverts `CrlExpiredOrNotFound` when the expiry is 0 or already past. Storage layout and the `getCrl` interface are unchanged. This matches the router check Automata shipped in DCAP v1.1 ([PR #76](https://github.com/automata-network/automata-dcap-attestation/pull/76), [commit 7a7f944](https://github.com/automata-network/automata-dcap-attestation/commit/7a7f9445ae1543384d3b5193b62199da13e9c22a)): `timestamp >= issuedAt && timestamp <= expiredAt`, with a zero bound treated as not found and reverting `CrlExpiredOrNotFound`. This reduction uses the model's `crlExpiry` mapping.

```diff
     error CrlNotFound(uint8 ca);
     error CertNotFound(uint8 ca);
+    error CrlExpiredOrNotFound(uint8 ca);

-        // @> VULN: a CRL is accepted whenever the bytes are nonempty; expiry and issuer are never checked
+        // FIX: nonempty bytes are not enough; the CRL must still be inside its validity window
         valid = ret.length > 0;
         if (!valid) {
             if (crl) {
                 revert CrlNotFound(ca);
             } else {
                 revert CertNotFound(ca);
             }
         }
+        // FIX: PCCSRouter v1.1 (PR #76): reject a CRL whose expiry is 0 or before block.timestamp
+        if (crl && (pcsDao.crlExpiry(ca) == 0 || block.timestamp > pcsDao.crlExpiry(ca))) {
+            revert CrlExpiredOrNotFound(ca);
+        }
```

**Why it stops the exploit.** `verifyCertChain` asks `getCrl(1)` for the platform CRL. The stored list is nonempty, so the old length check passed. Expiry is 0 and `block.timestamp` is 1, so the new check reverts `CrlExpiredOrNotFound`. The revert unwinds `verifyCertChain` and `run()`; the escrow keeps its 5 tokens and the caller holds 0. A current CRL (expiry 100) is still returned, an unlisted serial still verifies, and a listed serial is still rejected.

**Provenance.** Trail of Bits TOB-AUT-5 recommended checking that CRLs are up to date and match the issuer certificate ([report](https://github.com/trailofbits/publications/blob/master/reviews/2025-02-automata-dcap-attestation-onchain-pccs-securityreview.pdf)). Automata resolved the finding in PCCS PR #22, PCCS PR #23, [DCAP PR #19](https://github.com/automata-network/automata-dcap-attestation/pull/19) and [DCAP PR #20](https://github.com/automata-network/automata-dcap-attestation/pull/20). PR #19 added an expiry check on router reads but combined the bounds with `||` (`timestamp >= issuedAt || timestamp <= expiredAt`), so a CRL issued in the past still loaded after it expired; [commit 5eb2d3b2](https://github.com/automata-network/automata-dcap-attestation/commit/5eb2d3b2bd4a6e6ceca388cc6f8b2fdc09c452c6) renamed the error to `CrlExpiredOrNotFound` and kept the `||`. DCAP v1.1 ([PR #76](https://github.com/automata-network/automata-dcap-attestation/pull/76), commit 7a7f944) corrected the check to `&&` and added `empty = issuedAt == 0 || expiredAt == 0`, which reverts `CrlExpiredOrNotFound`. The patch reproduces that corrected behaviour with this model's `crlExpiry` mapping; the model has no `issuedAt`, so only the expiry bound is checked. PR #20 binds a CRL to its issuer by matching the CRL `authorityKeyIdentifier` to the issuer certificate `subjectKeyIdentifier`; this PoC's `Cert` has no key identifiers, so that half is not applied. The write-up Remediation also says to return the published revocation serial; that is the PoC control's shortcut, not the protocol fix. The protocol still returns the stored CRL once it is current.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53368-certificate-chain-verification-allows-expired-and-irrelevant.sol](patch/src/test/53368-certificate-chain-verification-allows-expired-and-irrelevant.sol); [test/53368-certificate-chain-verification-allows-expired-and-irrelevant_patch.sol](test/53368-certificate-chain-verification-allows-expired-and-irrelevant_patch.sol) runs the same `Exploit` against it.

```bash
cd 53368-certificate-chain-verification-allows-expired-and-irrelevant_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_expired_crl_pays_revoked_cert` (control, original code) | PASS: verification succeeds and the caller holds 5 tokens |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `CrlExpiredOrNotFound(1)`; the escrow keeps 5 tokens and the caller holds 0 |
| `test_patched_currentCrlStillPaysHonestCert` (functionality) | PASS: a current CRL is returned, serial 42 verifies, and the caller is paid 5 tokens |
| `test_patched_revokedAndExpiredCrlStillRejected` (functionality) | PASS: serial 1 on a current CRL is rejected; `getCrl(1)` reverts once that CRL expires |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `CrlExpiredOrNotFound` revert in `_getPcsAttestationData`.

## How to reproduce

```bash
cd 53368-certificate-chain-verification-allows-expired-and-irrelevant_exp
forge test -vv
```

`test_exploit_expired_crl_pays_revoked_cert` asserts verification succeeds and the caller holds 5 tokens. `test_control_expired_crl_keeps_the_bounty` expects the fixed claim to revert and the escrow to keep 5 tokens. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53368-certificate-chain-verification-allows-expired-and-irrelevant.md
- Trail of Bits review: https://github.com/trailofbits/publications/blob/master/reviews/2025-02-automata-dcap-attestation-onchain-pccs-securityreview.pdf
