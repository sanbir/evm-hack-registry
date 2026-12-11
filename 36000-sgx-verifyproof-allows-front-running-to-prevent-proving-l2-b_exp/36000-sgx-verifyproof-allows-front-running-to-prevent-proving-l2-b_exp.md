# Taiko — verifyProof can be front-run so the assigned prover is not paid

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/dos/griefing

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b_exp.sol](test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.md -->
<!-- date: 2024-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the assigned prover is paid **0** of a **5 TKO** block reward, and the block stays unproved |
| **Protocol** | Taiko `SgxVerifier.verifyProof` |
| **Vulnerable code** | `verifyProof` rotates `instances[id]` for any caller |
| **Bug class** | Missing caller check lets a copied proof front-run `TaikoL1.proveBlock` |
| **Finding** | Sigma Prime — Taiko · id 36000 |
| **Report** | [Sigma Prime Taiko review](https://github.com/sigp/public-audits/blob/master/reports/taiko/review.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.md) |
| **Status** | Restricted to TaikoL1 and higher-tier proofs in PR 15514. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`verifyProof` recovers the signer of `(id, currentInstance, newInstance)` and, if that signer is the current instance, stores the new instance. It does not require the caller to be `TaikoL1`.

The proof is public once the prover broadcasts it. A front-run submits it first. The instance moves. `TaikoL1.proveBlock` then calls `verifyProof` with the same signature, the recovered signer is no longer the current instance, and the call reverts.

The **5 TKO** reward stays in `TaikoL1`. The prover's balance stays **0**. The block is not proved. The same proof, with no front-run, pays the prover **5 TKO**.

`run()` does not warp. The signature was produced offline from the instance key and hardcoded. No cheatcode signs it.

## The vulnerable code

```solidity
address signer = ecrecover(digest, v, r, s);
require(signer == current && signer != address(0), "instance");
// @> VULN: any address can rotate the instance; TaikoL1 is not required
instances[id] = newInstance;
```

The audited function is stateful: `_replaceInstance(id, oldInstance, newInstance)`. After that replacement, `TaikoL1`'s later call sees an invalid instance and `proveBlock` reverts.

## Root cause

The proof authorizes an instance rotation, not a caller. The first transaction to present a valid signature consumes the rotation. The contract that was supposed to present it, `TaikoL1`, is not enforced.

## Preconditions

- `instances[1]` is the instance that signed `(1, instance, newInstance)`.
- `TaikoL1` holds a **5 TKO** reward for a successful prove.
- The same signature is what `proveBlock` will submit. Here it is the hardcoded signature of the known instance key.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Transfer **5 TKO** into `TaikoL1`. That is the reward `proveBlock` would pay.
2. Call `verifyProof` with the prover's signature. `instances[1]` becomes the new instance.
3. Call `TaikoL1.proveBlock` with the same signature. `verifyProof` reverts because the recovered signer is the old instance.
4. `proved[1]` stays false. The prover's TKO balance is **0**. `TaikoL1` still holds **5 TKO**.

Control: `proveBlock` is the first caller. The instance check passes, `proved[1]` is true, the prover receives **5 TKO**, and `TaikoL1`'s balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["TaikoL1 holds a 5 TKO prove reward"] --> B["Front-run calls verifyProof with the prover signature"]
  B --> C["instances of id 1 is replaced"]
  C --> D["TaikoL1.proveBlock submits the same signature"]
  D --> E["verifyProof reverts on the old instance"]
  E --> F["Prover is paid 0"]
  F --> G["5 TKO stays in TaikoL1 and the block is unproved"]
```

## Impact

The assigned prover receives **0** instead of **5 TKO**, and the block is not marked proved. Repeating the front-run delays proving for as long as the copied proofs keep landing first. The finding's resolution was to allow `verifyProof` only from `TaikoL1` and higher-tier proofs.

## Remediation

Require `msg.sender` to be `TaikoL1` or the next verifier in the tiered hierarchy before `_replaceInstance`.

## Fix

**Allow only TaikoL1 to call SgxVerifier.verifyProof.** `verifyProof` gets an `onlyTaiko`
modifier that reverts with `RESOLVER_DENIED` unless the caller is the registered `TaikoL1`.
This is the access control Taiko shipped in [PR #15514](https://github.com/taikoxyz/taiko-mono/pull/15514)
(`onlyTaikoOrCombinedVerifier`). The model has no address manager, so the allowed caller is
kept in a new `taiko` variable, appended after `instances`, that `TaikoL1` sets once from its
constructor. The signature check and every function signature stay as they were.

```diff
 contract SgxVerifier {
     mapping(uint32 => address) public instances;
+    address public taiko; // FIX: the TaikoL1 allowed to call verifyProof
 
+    error RESOLVER_DENIED();
+
     constructor(address instance) {
         instances[1] = instance;
     }
 
-    function verifyProof(uint32 id, address newInstance, uint8 v, bytes32 r, bytes32 s) external {
+    // FIX: stands in for resolve("taiko"): TaikoL1 registers itself once, from its constructor
+    function bindTaiko() external {
+        require(taiko == address(0), "bound");
+        taiko = msg.sender;
+    }
+
+    // FIX (Taiko PR #15514): only TaikoL1 may verify a proof and so rotate the instance
+    modifier onlyTaiko() {
+        if (msg.sender != taiko) revert RESOLVER_DENIED();
+        _;
+    }
+
+    function verifyProof(uint32 id, address newInstance, uint8 v, bytes32 r, bytes32 s) external onlyTaiko {
         address current = instances[id];
         bytes32 digest = keccak256(abi.encode(id, current, newInstance));
         address signer = ecrecover(digest, v, r, s);
-        // @> VULN: any address that presents the signature passes; TaikoL1 is not required
+        // the signature still has to come from the current instance; the caller is now checked too
         require(signer == current && signer != address(0), "instance");
         instances[id] = newInstance;
     }
```

`TaikoL1` registers itself when it is deployed:

```diff
     constructor(SgxVerifier verifier_, Reward reward_) {
         verifier = verifier_;
         reward = reward_;
+        verifier_.bindTaiko(); // FIX: register this TaikoL1 as the verifier's only caller
     }
```

**Why it stops the exploit.** The attack needs the front-runner's own `verifyProof` call to
consume the instance rotation before `TaikoL1.proveBlock` does. With the fix that call reverts
with `RESOLVER_DENIED`, because the caller is not the registered `TaikoL1`. `instances[1]` keeps
the old instance and `run()` reverts as a whole. In the patch test, `TaikoL1.proveBlock` then
submits the same proof: the block is proved and the assigned prover receives the **5 TKO**.

**Provenance.** Sigma Prime recommended allowing `verifyProof` only from `TaikoL1` and the
verifiers of the tiered proving hierarchy. Taiko's PR #15514 (merge commit `47b07bb`) added a
modifier that reverts `RESOLVER_DENIED` unless `msg.sender` is `resolve("taiko")` or
`resolve("tier_sgx_and_pse_zkevm")`. This model has neither the address manager nor a combined
verifier, so the patch checks one stored address, which `TaikoL1` registers in its constructor
(a second `bindTaiko` reverts with `bound`). The PR also bound the signed hash to the chain ID
and the verifier address; that guards against replay across deployments, not this front-run,
and is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.sol](patch/src/test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.sol);
[test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b_patch.sol](test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_front_run_blocks_the_prover` (control, original code) | PASS: instance rotated by the front-run, block not proved, prover paid 0, 5 TKO left in `TaikoL1` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RESOLVER_DENIED`; instance unchanged; `proveBlock` with the same proof then pays the prover 5 TKO |
| `test_patched_directFrontRunReverts` (outside caller) | PASS: a direct `verifyProof` call with the copied proof reverts, instance unchanged |
| `test_patched_proveBlockStillPaysProver` (functionality) | PASS: `TaikoL1` proves, the instance rotates, the prover receives 5 TKO; a second `bindTaiko` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed verifier. "Go to the fix" stops on the `onlyTaiko` check that
rejects the front-runner's call.

## Sources

- [AuditVault finding 36000](https://github.com/Auditware/AuditVault/blob/main/findings/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.md)
- [Sigma Prime Taiko review](https://github.com/sigp/public-audits/blob/master/reports/taiko/review.pdf)

### Taxonomy

- `severity/high`
- `vuln/access-control/missing-modifier`
- `vuln/dos/griefing`
