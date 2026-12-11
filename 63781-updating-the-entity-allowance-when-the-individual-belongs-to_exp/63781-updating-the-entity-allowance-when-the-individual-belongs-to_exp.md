# Remora: A single canTransfer from InvestorA inflates the allowance of EntityB and EntityD (entitie

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63781-updating-the-entity-allowance-when-the-individual-belongs-to.md -->

## Root cause

A single canTransfer from InvestorA inflates the allowance of EntityB and EntityD (entities InvestorA is not part of) by 2000 units each because co-group member InvestorB is their catalyst, corrupting 5/50-rule accounting; on the receiver path an under-allowanced unrelated entity makes a legitimate transfer return false (DoS).

```solidity
            uint256 len = groups[gId].individuals.length;
            for (uint256 i; i < len; ++i) {
                address ind = groups[gId].individuals[i];
                if (individualData[ind].numCatalyst != 0) // @> enters for ANY group member that is a catalyst, even when it is not `from`, so `from`'s transfer mutates unrelated entities
                    _updateEntityAllowance(true, ind, amount);
            }
```

## Why it's exploitable here

A single canTransfer from InvestorA inflates the allowance of EntityB and EntityD (entities InvestorA is not part of) by 2000 units each because co-group member InvestorB is their catalyst, corrupting 5/50-rule accounting; on the receiver path an under-allowanced unrelated entity makes a legitimate transfer return false (DoS).

## Attack path

```mermaid
flowchart TD
  S0["Token symbol storage"]
  S1["Map individual to their entities"]
  S2["Read an entity's allowance"]
  S3["Catalyst check on wrong individual"]
  S4["Load receiver's individual data"]
  H["A single canTransfer from InvestorA inflates the allowance of EntityB "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L40** — Token symbol storage: Setup: token metadata field on the security-token contract that enforces the 5/50 ownership rule.
2. **L83** — Map individual to their entities: Setup: `findEntity` links each individual to the entities they belong to, used to roll holdings up into entity allowances.
3. **L103** — Read an entity's allowance: Setup: returns an entity's current allowance under the 5/50 rule — the value the buggy update path corrupts.
4. **L119** — Catalyst check on wrong individual: Root cause: keying the update on a co-group member's `numCatalyst` inflates allowances of entities (EntityB, EntityD) the transferring investor never belonged to.
5. **L127** — Load receiver's individual data: On the receiver path, loads the recipient individual's data; the same catalyst mis-keying here under-allowances an unrelated entity.
6. **L146** — Read investor's catalyst count: Reads `numCatalyst` for an investor in the group — the field that decides, incorrectly, which entities get their allowance adjusted.
7. **L166** — canTransfer returns allowed: Returns true when checks pass, but the mis-keyed accounting can leave an unrelated entity under-allowanced so a legitimate transfer returns false (DoS).

## Fix

**Only adjust the allowance of entities the transferring party belongs to.** `_updateEntityAllowance`
now also receives the party whose transfer is being checked (`from` on the sender path, `to` on the
receiver path) and skips every entity of the group's catalyst that this party is not a member of. A
new view helper `_isPartOf` does the membership lookup in `findEntity`. No state variable, struct or
external function changes.

```diff
                 if (individualData[ind].numCatalyst != 0) // @> enters for ANY group member that is a catalyst, even when it is not `from`, so `from`'s transfer mutates unrelated entities
-                    _updateEntityAllowance(true, ind, amount);
+                    _updateEntityAllowance(true, ind, amount, from); // FIX: pass the transferring party
             }
 ...
                 if (individualData[ind].numCatalyst != 0) {
-                    if (!_updateEntityAllowance(false, ind, amount)) return false;
+                    if (!_updateEntityAllowance(false, ind, amount, to)) return false; // FIX: pass the receiving party
                 }
 ...
-    function _updateEntityAllowance(bool add, address inv, uint256 amount) internal returns (bool) {
+    function _updateEntityAllowance(bool add, address inv, uint256 amount, address party) internal returns (bool) {
         uint8 numCatalyst = individualData[inv].numCatalyst;
 ...
-            if (aData.catalyst != inv) continue;
+            if (aData.catalyst != inv || !_isPartOf(party, findEntity[inv][i])) continue; // FIX: skip entities `party` is not part of
 ...
+
+    // FIX: true if `party` belongs to `entity` (it is listed in party's findEntity).
+    function _isPartOf(address party, address entity) internal view returns (bool) {
+        address[] storage ents = findEntity[party];
+        for (uint256 i; i < ents.length; ++i) {
+            if (ents[i] == entity) return true;
+        }
+        return false;
+    }
```

**Why it stops the exploit.** A transfer from InvestorA still walks its whole group, so the loop
still reaches co-member InvestorB, the catalyst of EntityA, EntityB and EntityD. Before the fix every
one of those entities was credited 2000 (amount 1000, equity 5000). Now only EntityA and EntityC, the
two entities InvestorA belongs to, are credited; EntityB and EntityD fail `_isPartOf(InvestorA, …)`
and stay at 1,000,000. The PoC's own check `entityB_after > entityB_before` therefore reverts with
`no corruption` and no corrupted-allowance marker is minted. On the receiver path, a starved entity the
receiver is not part of no longer makes `canTransfer` return false, while a starved entity the
receiver does belong to still does.

**Provenance.** Cyfrin's recommendation in the
[Remora Dynamic Tokens v2.1 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md):
do not update the allowances of entities that `from` or `to` are not part of. Remora acknowledged the
finding without a code change, answering that a group should be treated as one individual, so any
member's transfer may affect every entity tied to the group; there is no fix commit to adopt. The
patch implements the recommendation as a per-entity membership check; the helper is appended after
`_updateEntityAllowance` so the vulnerable lines keep their numbers.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63781-updating-the-entity-allowance-when-the-individual-belongs-to.sol](patch/src/test/63781-updating-the-entity-allowance-when-the-individual-belongs-to.sol);
[test/63781-updating-the-entity-allowance-when-the-individual-belongs-to_patch.sol](test/63781-updating-the-entity-allowance-when-the-individual-belongs-to_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63781-updating-the-entity-allowance-when-the-individual-belongs-to_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transferFromInvestorA_corruptsUnrelatedEntityB` (control, original code) | PASS: EntityB goes from 1,000,000 to 1,002,000; 2000 corrupted-allowance marker minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no corruption`; marker balance 0; replayed transfer leaves EntityB and EntityD at 1,000,000 |
| `test_patched_senderCreditsOwnEntities` (sender path) | PASS: EntityA and EntityC credited 2000 each, EntityB and EntityD unchanged; an entity sender still gets `amount` |
| `test_patched_receiverLimitStillEnforced` (receiver path) | PASS: starved unrelated EntityB (1999) no longer blocks the transfer; EntityA and EntityC debited 2000; a starved EntityA still returns false |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `_isPartOf` membership check
that rejects EntityB for InvestorA's transfer.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63781-updating-the-entity-allowance-when-the-individual-belongs-to_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A single canTransfer from InvestorA inflates the allowance of EntityB and EntityD (entities InvestorA is not part of) by 2000 units each bec**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
