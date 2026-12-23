# Next Generation — Cross-chain signature replay via user-supplied domainSeparator

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/bridge · genome: permit-fork-replay · replay · cross-chain-message

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — domain A accepted on chain B → unauthorized EURF transfers cross-chain |
| **Protocol** | Next Generation |
| **Bug class** | User-supplied `domainSeparator` not bound to `block.chainid` |
| **Finding** | Code4rena 2025-01-next-generation H-01 · #56703 |
| **Report** | https://code4rena.com/reports/2025-01-next-generation |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`_verifySig` takes `domainSeparator` from the caller. Two chain deployments both accept the same domain label; independent nonces allow draining EURF on each chain under that domain.

**HARM:** attacker receives full user EURF balance on both modeled chains.

---

## Root cause

Domain separator is not computed on-chain with `chainid` / verifyingContract; no deadline.

## Preconditions

Same CREATE2-style deployment intent across chains; user has matching nonces and balances.

## Attack walkthrough

Execute meta-tx on chain A with DOMAIN_A → replay DOMAIN_A on chain B for independent nonce 0.

## Diagrams

```mermaid
flowchart TD
    A["User signs under DOMAIN_A"] --> B["fwdA.execute DOMAIN_A"]
    B --> C["EURF drained on chain A"]
    A --> D["fwdB.execute DOMAIN_A"]
    D --> E["EURF drained on chain B"]
    D --> F["No chainid binding"]
```

## Impact

Cross-chain unauthorized transfers of EURF via gasless forwarder.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.md)
- Report: https://code4rena.com/reports/2025-01-next-generation
- Reduced source provenance: github.com/code-423n4/2025-01-next-generation@499cfa50 contracts/Forwarder.sol

## Fix

**Bind Forwarder signatures to chain id and verifying contract.** `_verifySig` now
requires the caller-supplied `domainSeparator` to equal `getDomainSeparator()`, which
hashes `block.chainid` and `address(this)`. `execute`'s signature, the request encoding,
and the storage layout stay the same.

```diff
         require(typeHashes[requestTypeHash], "NGEUR Forwarder: invalid request typehash");
-        // FIX: compute domainSeparator on-chain with chainid + verifyingContract; enforce deadline
+        // FIX: bind the digest to this chain and this Forwarder; reject a caller-supplied foreign domain
+        require(domainSeparator == getDomainSeparator(), "NGEUR Forwarder: invalid domain separator");
         bytes32 digest = keccak256(
-            abi.encodePacked("\x19\x01", domainSeparator, keccak256(_getEncoded(req, requestTypeHash, suffixData))) // @> VULN: domainSeparator is user-supplied — not bound to block.chainid
+            abi.encodePacked("\x19\x01", domainSeparator, keccak256(_getEncoded(req, requestTypeHash, suffixData)))
         );
         require(_recover(digest, sig) == req.from, "NGEUR Forwarder: signature mismatch");
     }
 
+    /// @notice EIP-712 domain: chain id + this verifying contract (the per-deployment salt).
+    function getDomainSeparator() public view returns (bytes32) {
+        return keccak256(
+            abi.encode(
+                keccak256("EIP712Domain(uint256 chainId,address verifyingContract)"),
+                block.chainid,
+                address(this)
+            )
+        );
+    }
+
     function _getEncoded(
```

**Why it stops the exploit.** `run()` still submits the `DOMAIN_A` signatures to the first
Forwarder. That label is not `getDomainSeparator()` for this chain and this contract, so
`fwdA.execute` reverts with `NGEUR Forwarder: invalid domain separator`. The chain-B replay
never runs. The user keeps 1000 EURF on both deployments, the attacker receives 0, and both
nonces stay 0.

**Provenance.** Code4rena H-01 recommends computing `domainSeparator` on-chain with
`block.chainid` ([report](https://code4rena.com/reports/2025-01-next-generation)). The
sponsors said a salt and `block.chainid` are both required because they intend the same
Forwarder address on several chains. The contest repository and the protocol copy have no
fix commit; the sponsors held Forwarder deployment. This patch is that recommendation:
`address(this)` is the per-deployment salt. The deadline check is omitted here: it is also
finding M-03 and would change `ForwardRequest` encoding, which this reduction does not model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.sol](patch/src/test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie.sol);
[test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie_patch.sol](test/56703-h-01-cross-chain-signature-replay-attack-due-to-user-supplie_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker receives 1000 EURF on both deployments |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NGEUR Forwarder: invalid domain separator`; user keeps 1000 EURF on A and B, attacker 0, nonces 0 |
| `test_patched_honestMetaTxStillWorks` (honest gasless transfer) | PASS: a signature under `getDomainSeparator()` pays the recipient 1000 EURF and advances the nonce to 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Forwarder. "Go to the fix" stops inside the first Forwarder on the new `require` in `_verifySig`,
where `DOMAIN_A` fails the comparison with `getDomainSeparator()` and the call reverts.
