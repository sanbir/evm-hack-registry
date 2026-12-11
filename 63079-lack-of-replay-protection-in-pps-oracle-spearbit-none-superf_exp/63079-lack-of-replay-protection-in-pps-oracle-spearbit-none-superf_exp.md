# Superform — a PPS signature with no nonce is replayed and the redeem pays 100 too much

> **Vulnerability classes:** vuln/auth/signature-replay · vuln/oracle/stale-price

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf_exp.sol](test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the second use of one signature sets PPS to **2 ether** and a 100-share redeem pays **200 ASSET** instead of **100**. Off by **100 ASSET** |
| **Protocol** | Superform v2 periphery, ECDSA PPS oracle |
| **Vulnerable code** | `update` hashes `strategy, pps, stdev, validator, totalValidators, timestamp` and never consumes a nonce |
| **Bug class** | Signature replay of a stale PPS |
| **Finding** | Spearbit (MiloTruck) — Superform v2 periphery, June 2025 · id 63079 |
| **Report** | [Superform v2 periphery review](https://github.com/spearbit/portfolio/blob/master/pdfs/Superform-v2-periphery-Spearbit-Security-Review-June-2025.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.md) |
| **Status** | Reproduced here as a local synthetic. The signer key is held locally and one signature is precomputed. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The PPS message hash has no nonce. A signature over PPS = **2 ether** is accepted, a fresh price of **1 ether** is posted, and the same signature is accepted again. That second use puts the stale price back.

A redeemer with **100 shares** is then paid `100 * 2 = 200 ASSET`. At the fair PPS the payout is **100 ASSET**. The difference is **N = 100 ASSET**.

Control puts `nonce` in the hash and increments it. The first submission succeeds and consumes nonce 0. The second submission of that signature reverts. The fresh PPS stays **1 ether**, and the redeem pays **100 ASSET**.

## The vulnerable code

```solidity
bytes32 messageHash = keccak256(abi.encodePacked(strategy, price, stdev, validator, totalValidators, timestamp));
bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
address recovered = ecrecover(ethSigned, v, r, s);
require(recovered == signer, "signer");
uses += 1;
pps = price; // @> VULN: no nonce is consumed
```

The fix is to append `nonce` to the packed payload and increment it inside the successful update.

## Root cause

Verification only checks that the recovered signer is the validator. The signed bytes do not include a nonce, a chain id, or the oracle address, and the oracle does not record that this digest was already used. Any caller who has seen the signature can submit it again after a newer price is posted.

## Preconditions

- The validator key is `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`. The signature below was produced offline for strategy `0xbeeF`, PPS `2 ether`, stdev `0`, that validator, total validators `1`, and timestamp `1700000000`.
- The vault holds **200 ASSET** and the caller has **100 shares**.
- A fresh PPS of **1 ether** is posted between the two submissions.

## Attack walkthrough

1. Mint 200 ASSET into the vault and 100 shares to the redeemer.
2. Submit the precomputed signature. The oracle sets PPS to 2 ether. `uses` is 1.
3. Post the fresh PPS of 1 ether.
4. Submit the same `v`, `r`, and `s` again. PPS returns to 2 ether. `uses` is 2.
5. Redeem. Payout is 200 ASSET. Fair payout is 100 ASSET. `offBy` is 100 ASSET.

Control signs the same fields plus nonce 0. The first update consumes the nonce. The second update reverts with `signer`. Redeem pays 100 ASSET.

## Diagrams

```mermaid
flowchart TD
  A["One signature quotes PPS of 2 ether"] --> B["First submission sets PPS to 2"]
  B --> C["A fresh update sets PPS to 1 ether"]
  C --> D["The same signature is accepted again"]
  D --> E["PPS is stale at 2 ether"]
  E --> F["100 shares redeem for 200 ASSET instead of 100"]
```

## Impact

The redeemer receives **200 ASSET** for 100 shares. The fair amount at PPS 1 ether is **100 ASSET**. The vault overpays by **100 ASSET** because the second use of the signature restored the stale price.

## Remediation

Include a nonce in the signed payload and increment it when the signature is accepted. A repeated submission then recovers a different signer and reverts.

## Fix

**Sign the PPS update over chain id, oracle address and a nonce, and consume the nonce.**
`update` now hashes `block.chainid`, `address(this)` and the oracle's `nonce` together with the
price fields, and increments `nonce` when it accepts a signature. The new `nonce` variable is
appended after `uses`, so the existing slots and the external interface are unchanged. This is
the fix Superform shipped in `ECDSAPPSOracle`
([EIP-712 domain, commit 6f736c8](https://github.com/superform-xyz/v2-periphery/commit/6f736c8188e1ec96591d7abd8ae90487118f5188),
[nonce, commit 46d3988](https://github.com/superform-xyz/v2-periphery/commit/46d3988f36acf59711391e4a8fc887b17525ef61)).

```diff
     uint256 public uses;
+    uint256 public nonce; // FIX: consumed by every accepted signature
 
     ) external {
-        bytes32 messageHash = keccak256(abi.encodePacked(strategy, price, stdev, validator, totalValidators, timestamp));
+        bytes32 messageHash = keccak256(
+            abi.encodePacked(block.chainid, address(this), strategy, price, stdev, validator, totalValidators, timestamp, nonce)
+        );
         bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
         address recovered = ecrecover(ethSigned, v, r, s);
         require(recovered == signer, "signer");
-        // @> VULN: nothing consumes a nonce, so this same signature sets the price again
+        // FIX: the digest binds chain id, oracle and nonce, and the nonce is consumed
         require(recovered == validator, "validator");
         uses += 1;
+        nonce += 1;
         pps = price;
```

**Why it stops the exploit.** The replay works because the second submission hashes to the same
digest as the first. With the nonce in the digest, the first accepted update moves `nonce` from
0 to 1, so the same `v`, `r` and `s` checked again recover some other address and
`require(recovered == signer)` reverts. In the PoC's own run the precomputed signature was made
over the price fields alone, so the patched oracle already rejects its first use: `run()` reverts
with `signer`, PPS stays at 1 ether and the redeemer gets 0 ASSET. With a signature made for the
patched oracle at nonce 0, the first use sets PPS to 2 ether, the replay after the fresh 1 ether
price reverts, and the 100-share redeem pays the fair 100 ASSET instead of 200. Binding the chain
id and the oracle's address also stops the same signature being used on another oracle or chain.

**Provenance.** Spearbit's recommendation (finding 5.2.4) was to append `nonces++` to the signed
payload and to sign over `_domainSeparatorV4()` so that `block.chainid` and `address(this)` are
covered. Superform shipped both in `ECDSAPPSOracle`: an EIP-712 digest with that domain, and a
nonce in the struct hash incremented after validation, later refined to a nonce per strategy. The
PoC's oracle uses an `eth_sign`-style digest and a single validator, so the patch puts the same
three values into its packed hash instead of importing OpenZeppelin's `EIP712`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.sol](patch/src/test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.sol);
[test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf_patch.sol](test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf_patch.sol)
runs the same `Exploit` against it and signs fresh updates with the validator's key.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_use_pays_the_stale_price` (control, original code) | PASS: signature used twice, PPS stuck at 2 ether, redeem pays 200 ASSET, off by 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `signer`; PPS 1 ether, no nonce consumed, redeemer paid 0 |
| `test_patched_replayOfValidSignatureRejected` (replay of a valid patched signature) | PASS: first use sets PPS 2 ether and nonce 1; the replay reverts with `signer`; redeem pays 100 ASSET |
| `test_patched_sequentialSignedUpdatesWork` (functionality) | PASS: updates at nonce 0 and 1 accepted, PPS 1.5 ether, redeem pays 150 ASSET |
| `test_patched_signatureBoundToOracle` (functionality) | PASS: a signature for one oracle reverts on another and is accepted by its own |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the new message hash, the digest
the precomputed signature no longer matches.

## Sources

- [AuditVault finding 63079](https://github.com/Auditware/AuditVault/blob/main/findings/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.md)
- [Spearbit Superform v2 periphery review, June 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Superform-v2-periphery-Spearbit-Security-Review-June-2025.pdf)

### Taxonomy

- `severity/high`
- `sector/oracle`
- `platform/spearbit`
