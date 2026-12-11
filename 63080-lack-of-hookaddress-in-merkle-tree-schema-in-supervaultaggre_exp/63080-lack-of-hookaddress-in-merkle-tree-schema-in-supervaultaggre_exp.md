# Superform — a merkle proof for one hook is accepted for another, and 100 ASSET moves

> **Vulnerability classes:** vuln/access-control/missing-validation · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre_exp.sol](test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a proof built for hook A is accepted for hook B and **100 ASSET** is transferred |
| **Protocol** | Superform v2 periphery, SuperVaultAggregator |
| **Vulnerable code** | `leafFor` hashes the hook arguments and does not include the hook address |
| **Bug class** | Merkle leaf omits the hook, so two hooks share an authorization |
| **Finding** | Spearbit (MiloTruck) — Superform v2 periphery, June 2025 · id 63080 |
| **Report** | [Superform v2 periphery review](https://github.com/spearbit/portfolio/blob/master/pdfs/Superform-v2-periphery-Spearbit-Security-Review-June-2025.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.md) |
| **Status** | Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The authorization leaf is `keccak256(args)`. It does not contain the hook address. A one-leaf tree whose root is that hash was created for hook A (deposit) and the amount **100 ASSET**. Hook B (withdraw) presents the same amount and an empty proof. The leaf matches, and the aggregator transfers **100 ASSET** to the caller.

Control hashes `(hook, args)`. The root is bound to hook A. The same empty proof for hook B reverts. The **100 ASSET** stays in the aggregator.

## The vulnerable code

```solidity
function leafFor(bytes memory args) public pure returns (bytes32) {
    // @> VULN: the leaf is the args only, so two hooks with the same args share a proof
    return keccak256(bytes.concat(keccak256(args)));
}
```

The fix is `keccak256(bytes.concat(keccak256(abi.encode(hook, args))))`.

## Root cause

Deposit and redeem hooks in this system encode the same `address + uint256` arguments. A leaf that ignores the hook address cannot tell those calls apart, so a proof minted for one hook authorizes the other.

## Preconditions

- The aggregator holds **100 ASSET**.
- The merkle root is the leaf of `abi.encode(100 ASSET)` and the proof is empty. That root was intended for hook A.
- The caller executes hook B with the same amount.

## Attack walkthrough

1. Mint 100 ASSET into the aggregator.
2. Compute the leaf from the amount alone and store it as the root.
3. Call `execute` with hook B, the same amount, and an empty proof.
4. The recomputed leaf equals the root. The proof passes.
5. The aggregator transfers 100 ASSET to the caller and records `moved = 100`.

Control stores `leafFor(hook A, args)` as the root. `execute(hook B, ...)` reverts with `proof`. The caller receives 0. The aggregator still holds 100 ASSET.

## Diagrams

```mermaid
flowchart TD
  A["Root is the leaf of 100 ASSET with no hook"] --> B["Hook B submits that amount and an empty proof"]
  B --> C["The leaf matches because the hook was not hashed"]
  C --> D["The aggregator transfers 100 ASSET"]
  D --> E["Hook A was the hook the root was meant for"]
```

## Impact

The caller receives **100 ASSET** using a proof that does not authorize hook B. The aggregator balance falls from 100 ASSET to 0.

## Remediation

Include the hook address in the leaf preimage, and reject a proof whose leaf was built for a different hook.

## Fix

**Hash the hook address into the merkle leaf.** `execute()` now builds the leaf from
`abi.encode(hook, args)` instead of the arguments alone. This is the leaf schema Superform shipped
([v2-periphery PR #10](https://github.com/superform-xyz/v2-periphery/pull/10)). The storage layout
and the external interface are unchanged, and the public `leafFor(bytes)` helper keeps its
signature.

```diff
     function leafFor(bytes memory args) public pure returns (bytes32) {
-        // @> VULN: the leaf is the args only, so two hooks with the same args share a proof
+        // FIX: execute() passes abi.encode(hook, args), so each leaf is bound to one hook
         return keccak256(bytes.concat(keccak256(args)));
     }
 
     function execute(address hook, uint256 amount, bytes32[] calldata proof) external {
-        bytes32 leaf = leafFor(abi.encode(amount));
+        bytes32 leaf = leafFor(abi.encode(hook, abi.encode(amount))); // FIX: hash the hook address into the leaf
         bytes32 computed = leaf;
```

**Why it stops the exploit.** The attack relies on hook B producing the same leaf as the root
that never named it. With the fix, `execute(HOOK_B, 100 ASSET, [])` hashes hook B's address into
the leaf. That leaf does not equal the stored root, so `require(computed == root, "proof")`
reverts. `run()` reverts with `proof`, nothing is transferred, `moved` stays 0 and the attacker
ends with 0 ASSET. Built the patched way, a root authorizing hook A for 100 ASSET also rejects
hook B with the same arguments and the same empty proof. The aggregator keeps its 100 ASSET.

**Provenance.** Spearbit (MiloTruck) recommended
`_createLeaf(address hookAddress, bytes hookArgs)` returning
`keccak256(bytes.concat(keccak256(abi.encode(hookAddress, hookArgs))))`. Superform shipped exactly
that in PR #10 ("introduce hook address in merkle tree"), passing the hook address in from
`_validateSingleHook`. The PoC's `Exploit` calls the public `leafFor(bytes)` helper, so the patch
keeps that helper and adds the hook to its preimage at the call site in `execute()`.
`leafFor(abi.encode(hook, abi.encode(amount)))` is byte-for-byte Superform's fixed leaf, and the
patch test asserts this.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.sol](patch/src/test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.sol).
[test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre_patch.sol](test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_hook_b_reuses_hook_a_proof` (control, original code) | PASS: hook B reuses the args-only root, 100 ASSET moved to the attacker, aggregator empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `proof`; attacker holds 0 ASSET, `moved` is 0 |
| `test_patched_hookAProofRejectedForHookB` (cross-hook replay, patched root) | PASS: root for hook A and 100 ASSET; hook B with the same args and empty proof reverts with `proof`, aggregator keeps 100 ASSET |
| `test_patched_authorizedHooksStillExecute` (functionality) | PASS: two-leaf tree; hook A moves 100 and hook B moves 40 with their own proofs; leaf equals Superform's fixed schema; hook A's proof for hook B reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed aggregator. "Go to the fix" stops on the leaf computation in
`execute()`, which now hashes hook B's address. The proof check right after it reverts.

## Sources

- [AuditVault finding 63080](https://github.com/Auditware/AuditVault/blob/main/findings/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.md)
- [Spearbit Superform v2 periphery review, June 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Superform-v2-periphery-Spearbit-Security-Review-June-2025.pdf)

### Taxonomy

- `severity/high`
- `sector/vault`
- `platform/spearbit`
