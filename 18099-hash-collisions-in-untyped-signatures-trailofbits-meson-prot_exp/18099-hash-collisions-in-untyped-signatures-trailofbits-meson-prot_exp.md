# Meson untyped signatures — one digest authorizes two swap layouts

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/auth/signature-replay · vuln/logic/missing-validation
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.md -->
<!-- date: 2022-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000.000000 USDC released to the attacker. The signature authorized a different swap: 61,063.167274 USDC in, net 461.499071 USDC, out-token index 9 |
| **Vulnerable contract** | `MesonPool.releaseBody` (reduction of `MesonHelpers._checkReleaseSignature`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Untyped eth_sign over a 32-byte word shared by request and release |

## TL;DR

Meson's legacy path signs both a swap request and a swap release as `"\x19Ethereum Signed Message:\n32"` plus one 32-byte word. The release word is `keccak256(abi.encodePacked(encodedSwap, recipient))`. Grinding the free salt custom-data produces a real collision `swap1 = keccak256(swap2 ‖ attacker)`. The initiator's request signature on swap1 (out-token 9, net 461.499071 USDC) is accepted as the release of swap2, and the pool pays the attacker 1,000 USDC. The same bytes fail an EIP-712 domain-separated release digest.

## Background

Trail of Bits reviewed Meson in October 2022 (TOB-MES-1, high, cryptography). Posting or releasing a swap requires an ECDSA signature. A bit in the encoded swap selects EIP-712 or legacy EIP-191. For the legacy path both messages are 32 bytes under the same `"\n32"` prefix, so a request word that equals a release body is valid in both checks. The report estimates a full production search, with amount, chain, and token fields pinned, at 2^60 to 2^70 tries. This reduction keeps Meson's documented packing (`version:uint8|amount:uint40|salt:uint80|fee:uint40|expireTs:uint40|outChain:uint16|outToken:uint8|inChain:uint16|inToken:uint8`) and the exact untyped hashes, and grinds only the salt's custom-data bits until the hash is a postable swap with a different amount and out-token.

## The vulnerable code

```solidity
function releaseBody(uint256 encodedSwap, address recipient) public pure returns (bytes32 inner) {
    // @> VULN: untyped release body is keccak256(encodedSwap, recipient) with no message type
    inner = keccak256(abi.encodePacked(encodedSwap, recipient));
}
```

The request digest is `keccak256(abi.encodePacked(ETH_SIGN_HEADER, encodedSwap))` with the same 28-byte header `bytes28(0x19457468657265756d205369676e6564204d6573736167653a0a3332)`. The release digest wraps `inner` in that same header. No type tag, and the recipient is not bound except as raw packed bytes inside the inner hash.

## Root cause

The encoding is not injective across message types. Any `swap1`, `swap2`, and `recipient` with `swap1 = keccak256(abi.encodePacked(swap2, recipient))` share one eth_sign digest. The signer authorizes swap1's fields. `release` pays swap2's locked net to whatever recipient completes the collision.

## Preconditions

- The initiator signs the untyped request for swap1. The private key is held here so the signature can be precomputed. There is no `vm.sign`.
- swap2 is a locked non-typed USDC swap, ETH `0x003c` to BSC `0x02ca`, amount 1,000e6, fee 0.
- swap1 passes the request checks: version 1, non-typed bit, in-token 1, out-token not 1, amount at most 100,000e6, and LP fee strictly below the amount.
- The pool holds the 1,000 USDC.

## Attack walkthrough

1. `fund` mints 1,000e6 USDC into the pool ([output.txt:69](output.txt)).
2. `lock` records swap2 for initiator `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`.
3. `checkRequest` on swap1 recovers that initiator from the precomputed signature. Digest `0x03881d817c4bb80041d67d8105a77c1fc9227664064ea8523099f7801f1c654e` ([output.txt:76](output.txt)). Decoded swap1: amount 61,063.167274 USDC, fee 60,601.668203 USDC, net 461.499071 USDC, out-token 9.
4. `release(swap2, attacker, v, r, s)` feeds the same digest to `ecrecover` and gets the same initiator ([output.txt:80](output.txt)).
5. The pool transfers 1,000e6 USDC to `0x1111111111111111111111111111111111111111` ([output.txt:82](output.txt)). The initiator's balance stays 0 ([output.txt:92](output.txt)).
6. `assertEq` records the collision `swap1 = keccak256(swap2, attacker)` ([output.txt:180](output.txt)) and the two amounts ([output.txt:134](output.txt), [output.txt:158](output.txt)).
7. Control: `releaseTyped` hashes `\x19\x01 ‖ domainSeparator ‖ keccak256(Release(...))`. The same `(v, r, s)` recovers `0xda4Ee892A352aF486C286bcA64091534243C1cc9`, not the initiator, and returns false ([output.txt:85](output.txt)). The typed-only test leaves the 1,000 USDC in the pool ([output.txt:51](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Sign[Initiator signs untyped request for swap1] --> Collide[swap1 equals keccak of swap2 and attacker]
    Collide --> Lock[Pool locks 1000 USDC against swap2]
    Lock --> Release[Untyped release accepts that signature]
    Release --> Pay[1000 USDC moves to the attacker]
    Pay --> Typed[EIP-712 domain separator rejects the same bytes]
```

## Impact

The attacker receives 1,000.000000 USDC (1,000,000,000 base units). The signature authorized a different layout: 61,063.167274 USDC in, a 60,601.668203 USDC LP fee, a 461.499071 USDC net, and out-token index 9 rather than USDC index 1. The initiator is paid nothing. A second call through the typed digest does not move funds.

## Remediation

Prefix untyped messages with the message type and include every field in the top-level digest, as the review recommends, or verify legacy signatures as EIP-712 digests passed to `eth_sign`. `releaseTyped` is that control: the same signature bytes do not recover the initiator.

## Fix

**Sign the legacy release as a 52-byte message instead of a 32-byte hash.** `releaseDigest` now
hashes `"\x19Ethereum Signed Message:\n52"` followed by the raw `encodedSwap` and `recipient`. The
untyped request is unchanged (`"\n32"` over `encodedSwap`). `releaseBody` stays as an unused view,
so the interface and storage layout do not change. This is the legacy release format in Meson's
later contracts ([public copy of `MesonHelpers.sol`](https://github.com/InPlusLab/FSE24-SmartAxe/blob/55c49119a0d9584efe69d215274523c8b4877c81/DataSet/Meson/contract/utils/MesonHelpers.sol#L313-L319)).

```diff
     function releaseBody(uint256 encodedSwap, address recipient) public pure returns (bytes32 inner) {
-        // @> VULN: untyped release body is keccak256(encodedSwap, recipient) with no message type, so a request word can collide with it
+        // Pre-fix 32-byte release body. FIXED: releaseDigest no longer signs this hash (kept as a view only)
         inner = keccak256(abi.encodePacked(encodedSwap, recipient));
-        // FIX: prefix REQUEST vs RELEASE and bind every field, or use the EIP-712 digest in releaseTyped.
+        // FIX: the release now signs the raw 52-byte message, see releaseDigest below.
     }
 
     function releaseDigest(uint256 encodedSwap, address recipient) public pure returns (bytes32 digest) {
-        bytes32 inner = releaseBody(encodedSwap, recipient);
-        digest = keccak256(abi.encodePacked(ETH_SIGN_HEADER, inner));
+        // FIX: eth_sign over the 52 bytes encodedSwap ‖ recipient under "\x19Ethereum Signed Message:\n52"
+        digest = keccak256(abi.encodePacked(bytes28(0x19457468657265756d205369676e6564204d6573736167653a0a3532), encodedSwap, recipient));
     }
```

**Why it stops the exploit.** The attack relies on both messages being eth_sign over a 32-byte
word, so that `swap1 = keccak256(swap2 ‖ attacker)` gives them the same digest. After the fix a
release is a 52-byte message with its own length in the prefix, and a request is a 32-byte one, so
no request can share a digest with any release. The collision still holds as a hash identity, but it
no longer appears in the signed bytes. `checkRequest` still accepts the initiator's signature on
swap1. `release(swap2, attacker, v, r, s)` recovers a different address and reverts with
`Invalid signature`. The attacker gets 0 USDC, and in the funded-pool test the pool keeps its 1,000
USDC and swap2 stays locked.

**Provenance.** Trail of Bits (TOB-MES-1) recommended prefixing untyped messages with the message
type (`REQUEST` / `RELEASE`) and putting every field in the top-level digest. Meson's later code does
the second part and separates the two messages by length instead of by a type tag: the non-typed
release digest is `keccak256(abi.encodePacked(ETH_SIGN_HEADER_52, encodedSwap, recipient))`, and the
non-typed request keeps `ETH_SIGN_HEADER` (`"\n32"`). The link above is a public copy of that source
in a research dataset, because Meson's own contract repository is no longer public and its Ethereum
implementation is not verified on Etherscan. The patch inlines the `"\n52"` header as a `bytes28`
literal, the same way the audited code wrote the `"\n32"` header. The Remediation section's
EIP-712 alternative also works, but it is not what Meson shipped for the legacy path.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.sol](patch/src/test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.sol).
[test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot_patch.sol](test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_signature_releases_a_different_swap` (control, original code) | PASS: the swap1 request signature releases swap2, and the attacker receives 1,000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: request and release digests differ. `run()` reverts with `Invalid signature`. With the pool funded and swap2 locked, the same release reverts too: the attacker has 0 USDC, the pool keeps 1,000 USDC and swap2 stays locked |
| `test_patched_honestReleaseStillPays` (functionality) | PASS: the initiator signs the 52-byte release, and it pays the recipient 1,000 USDC. The same signature reverts for another recipient, and the swap1 request signature still verifies |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the new release digest in
`releaseDigest`, just before the signature check reverts.

## How to reproduce

```bash
cd evm-hack-registry/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot_exp
forge test -vvvv
```

## Sources

- [AuditVault finding 18099](https://github.com/Auditware/AuditVault/blob/main/findings/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.md)
- [Trail of Bits, Meson Protocol review](https://github.com/trailofbits/publications/blob/master/reviews/MesonProtocol.pdf) (October 2022, TOB-MES-1, `contracts/utils/MesonHelpers.sol`)
- [Synthetic](test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/MesonProtocol.pdf*
