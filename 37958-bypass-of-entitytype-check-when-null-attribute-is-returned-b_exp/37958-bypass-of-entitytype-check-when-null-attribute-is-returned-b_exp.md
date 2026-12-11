# Tradable — a null Quadrata business attribute passes an Individual-only deal

> **Vulnerability classes:** `vuln/access-control/broken-logic` · `vuln/logic/missing-validation`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b_exp.sol](test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an account with no business attribute receives **1,000 DEAL** from an Individual-only allocation |
| **Protocol** | Tradable onchain v2, `QuadrataKYCVerifier` |
| **Vulnerable code** | `isBusiness = isBusinessEqual(true) && !expired` |
| **Bug class** | Null Quadrata attribute is treated as "not a business" |
| **Finding** | Spearbit / Cergyk — Tradable, July 2024 · id 37958 |
| **Report** | [Tradable Spearbit review](https://github.com/spearbit/portfolio/blob/master/pdfs/Tradable-Spearbit-Security-Review-July2024.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

When a deal requires `EntityType.Individual`, the verifier sets `isBusiness` from `businessAttribute.value.isBusinessEqual(true) && !expired`. A missing attribute is `bytes32(0)`. That value is not "is business", so `isBusiness` is false and neither revert runs. The account is marked eligible and is paid the restricted allocation.

A control verifier reverts on a null attribute, and also reverts when the attribute is an explicit business.

## The vulnerable code

```solidity
bool isBusiness = reader.isBusinessEqual(businessAttribute, true) && !reader.isExpired(account); // @> VULN
if (entityType == EntityType.Individual && isBusiness) {
    revert EntityTypeCheckFailed(account);
}
if (entityType == EntityType.Business && !isBusiness) {
    revert EntityTypeCheckFailed(account);
}
dealToken.mint(account, ALLOCATION);
```

The fix is to reject a null attribute before the flag is interpreted:

```diff
 bytes32 businessAttribute = reader.businessOf(account);
+require(businessAttribute != bytes32(0), "null attribute");
```

## Attack walkthrough

1. The deal's required entity type is Individual.
2. The account has a DID. `businessOf` is left at `bytes32(0)`.
3. `isBusinessEqual(true)` is false, so the expiry check is skipped and `isBusiness` is false.
4. The Individual revert needs `isBusiness == true`. The Business revert needs the deal to be Business. Neither fires.
5. The verifier mints 1,000 DEAL.

## Diagrams

```mermaid
flowchart TD
  A["Account has a DID and a null business attribute"] --> B["Deal requires EntityType Individual"]
  B --> C["isBusinessEqual true is false on bytes32 zero"]
  C --> D["Both entity-type reverts are skipped"]
  D --> E["Verifier mints 1000 DEAL"]
```

## Impact

An account that never proved it is an individual takes an Individual-only deal allocation. In this reduction that is 1,000 DEAL. A business that simply omitted the attribute is treated the same way.

## Fix

**Reject a null Quadrata business attribute before checking the entity type.** `verifyEligibility()`
now requires `businessAttribute != bytes32(0)` right after reading it, so a missing attribute can
no longer be read as "not a business". The check runs for every deal type, as Tradable's fix
does (verification reverts for null attributes). Storage and interface are unchanged, and an
explicit business flag is still handled by the two existing `EntityType` checks.

```diff
         bytes32 businessAttribute = reader.businessOf(account);
+        require(businessAttribute != bytes32(0), "null attribute"); // FIX: a missing Quadrata attribute fails closed
         EntityType entityType = requiredType;
         if (entityType != EntityType.Any) {
-            bool isBusiness = reader.isBusinessEqual(businessAttribute, true) && !reader.isExpired(account); // @> VULN: null business is not a business, so Individual deals skip both reverts
+            bool isBusiness = reader.isBusinessEqual(businessAttribute, true) && !reader.isExpired(account); // only an explicit, unexpired business flag reaches here as true
             if (entityType == EntityType.Individual && isBusiness) {
                 revert EntityTypeCheckFailed(account);
             }
             if (entityType == EntityType.Business && !isBusiness) {
                 revert EntityTypeCheckFailed(account);
             }
         }
-        // FIX: require(businessAttribute != bytes32(0), "null attribute");
         dealToken.mint(account, ALLOCATION);
```

**Why it stops the exploit.** The attack gives the account a DID and leaves `businessOf` at
`bytes32(0)`. On the original code that null value made `isBusiness` false, so the Individual-only
deal skipped both reverts and minted 1,000 DEAL. With the fix, `verifyEligibility()` reverts with
`null attribute` before `isBusiness` is computed; the revert unwinds `run()`, so no DEAL is minted
(total supply stays 0) and the account is not marked eligible.

**Provenance.** Spearbit (Cergyk) recommended validating that `businessAttribute.value` is not
`bytes32(0)`, ideally for every queried attribute. Tradable fixed it in PR 23 and Spearbit
confirmed that verification now reverts for null attributes
([finding](https://github.com/Auditware/AuditVault/blob/main/findings/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.md)).
The Tradable repository and that PR are not public, so the code here is ours: it applies the
shipped behaviour to the business attribute of this reduction (the DID attribute was already
rejected when null). The revert string matches the PoC's own control contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.sol](patch/src/test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.sol);
[test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b_patch.sol](test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_null_business_attribute_receives_individual_allocation` (control, original code) | PASS: null attribute, account marked eligible and paid 1,000 DEAL |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `null attribute`; 0 DEAL minted, account not eligible |
| `test_patched_attestedIndividualStillReceivesAllocation` (functionality) | PASS: an account with an explicit not-a-business attribute still receives 1,000 DEAL |
| `test_patched_entityTypeChecksStillWork` (functionality) | PASS: a business still reverts with `EntityTypeCheckFailed` on the Individual deal and still receives 1,000 DEAL from a Business deal |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed verifier. "Go to the fix" stops on the new `require` that rejects
the null business attribute.

## Sources

- [AuditVault 37958](https://github.com/Auditware/AuditVault/blob/main/findings/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.md)
- [Spearbit Tradable review, July 2024](https://github.com/spearbit/portfolio/blob/master/pdfs/Tradable-Spearbit-Security-Review-July2024.pdf)
- Reduced from the `QuadrataKYCVerifier` lines quoted in that finding (`QuadrataKYCVerifier.sol` L138-L148). The audited repo is not public in the finding; the blamed expression is copied verbatim in behavior.
