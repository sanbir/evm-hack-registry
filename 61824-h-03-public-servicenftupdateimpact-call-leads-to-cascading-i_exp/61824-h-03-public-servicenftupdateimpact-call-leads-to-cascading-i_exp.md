# Virtuals — public impact recalculation redirects reward allocation

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/reward-calculation · vuln/logic/incorrect-state-transition

> **Reproduction:** self-contained Foundry PoC with no fork, RPC, or cheatcodes. Full trace: [output.txt](output.txt). Driver: [test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_exp.sol](test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `blockchain/evm` · `blockchain/evm/base` · `lang/solidity` · `sector/dex` · `sector/governance` · `sector/nft` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `impact/loss-of-funds/direct-drain` · genome: `single-function` · `direct-drain` · `reward-accounting`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an untrusted caller can turn a governed weight update into a 90-unit reward claim rather than the original 20 units. |
| **Protocol** | [Virtuals](https://code4rena.com/reports/2025-04-virtuals-protocol) |
| **Vulnerable code** | `ServiceNft.updateImpact` |
| **Finding** | Code4rena Virtuals, 2025-04 · #61824 (H-03) · reporter **TheDonH** |
| **Status** | Audit finding; local reduction models the reward-bearing impact rewrite. |
| **Compiler** | `^0.8.24` (local reduction) |

## TL;DR

Impact values determine the allocation used to mint rewards. `updateImpact` is public, and it persists a recalculated allocation using the current `datasetImpactWeight`. After governance changes that weight, any account can invoke the function and force an already-recorded impact to be rewritten before claiming.

The PoC records an initial 20 percent allocation, changes the governed weight to 90 percent, lets a public helper recalculate it, and claims 90 reward units.

## The vulnerable code

```solidity
_impacts[datasetId] = (rawImpact * datasetImpactWeight) / 10_000; // @> VULN
_impacts[proposalId] = rawImpact - _impacts[datasetId];
```

These reward-bearing assignments are reachable through a public function rather than a controlled accounting update.

## Root cause

A mutable governance parameter is combined with a permissionless state-changing recalculation. The design does not distinguish reading a new configuration from authorized migration of historic accounting records.

## Preconditions

- An impact has already been recorded and can later be claimed for rewards.
- `datasetImpactWeight` changes through its intended governance path.
- Any external account can call `updateImpact` before settlement.

## Attack walkthrough

1. A dataset impact is created with a 20 percent weight.
2. Governance changes the global weight to 90 percent.
3. An attacker calls the public recalculation entry point.
4. The persisted impact becomes 90, and the attacker claims 90 reward units.

## Diagrams

```mermaid
flowchart TD
    A[Impact recorded at 20 percent] --> B[Governance changes weight to 90 percent]
    B --> C[Untrusted caller invokes updateImpact]
    C --> D[Stored allocation overwritten]
    D --> E[Attacker claims 90 reward units]
```

## Remediation

Make impact mutation internal or restrict it to the protocol component that owns the accounting transition. If a governance migration is needed, use a bounded, explicitly authorized batch operation and snapshot the weight used for each settled record.

## Fix

**Make `ServiceNft.updateImpact` internal.** The function keeps the same body and storage layout; only its visibility changes from `public` to `internal`, which is the mitigation Code4rena recommended. After the change, an outside `updateImpact(uint256,uint256)` call matches no function and reverts. The reduced model's `setDatasetImpactWeight`, `configure`, `getImpact` and `claimDataset` stay as they were. This is the recommended fix; Virtuals marked H-03 informative, and the current protocol `ServiceNft` still declares `updateImpact` as `public`.

```diff
-    function updateImpact(uint256 virtualId, uint256 proposalId) public {
+    function updateImpact(uint256 virtualId, uint256 proposalId) internal {
         virtualId;
         uint256 datasetId = datasetOf[proposalId]; uint256 rawImpact = raw[proposalId];
         if (datasetId > 0) {
-            _impacts[datasetId] = (rawImpact * datasetImpactWeight) / 10000; // @> VULN: any caller can rewrite reward-bearing impact after governance changes the weight
+            _impacts[datasetId] = (rawImpact * datasetImpactWeight) / 10000; // FIX: impact is rewritten only from this contract's own mint/governance flow
             _impacts[proposalId] = rawImpact - _impacts[datasetId];
-            // FIX: make updateImpact internal or restrict it to the governance mint flow.
+            // FIX: make updateImpact internal so an outside caller cannot recompute a recorded impact.
         }
     }
```

The patched copy of the PoC's `Exploit` and `PublicCaller` still send the same `updateImpact(uint256,uint256)` calldata. They go through a one-function interface, because the patched contract no longer declares that function as public:

```diff
-contract PublicCaller { function recompute(ServiceNft service, uint256 proposalId) external { service.updateImpact(1, proposalId); } }
+contract PublicCaller { function recompute(ServiceNft service, uint256 proposalId) external { IServiceNftV1(address(service)).updateImpact(1, proposalId); } }
...
-        service.setDatasetImpactWeight(2000); service.configure(101, 9, 100, address(this)); service.updateImpact(1, 101);
+        service.setDatasetImpactWeight(2000); service.configure(101, 9, 100, address(this)); IServiceNftV1(address(service)).updateImpact(1, 101);
```

**Why it stops the exploit.** The original run records a dataset impact of 20, changes `datasetImpactWeight` from 2000 to 9000, lets `PublicCaller` recompute, and claims 90 reward units. With the fix, `run()` still sets the weight and configures the dataset, then the first `updateImpact(1, 101)` call reverts with empty data. `run()` reverts with it. Dataset impact stays 0, the rewrite to 90 never happens, and the reward token balance of the exploit stays 0.

**Provenance.** Code4rena recommended changing `updateImpact` from `public` to `internal` ([Virtuals report, H-03](https://code4rena.com/reports/2025-04-virtuals-protocol)). Virtuals marked the finding informative and did not ship that change; `protocol-contracts` `ServiceNft.updateImpact` is still `public`. An admin check would not close this PoC's model: `Exploit` deploys `ServiceNft`, so it becomes `admin`. The patch applies the recommended visibility change. The reduced model has no `mint` wrapper, so the honest path is a derived contract that calls the internal function.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i.sol](patch/src/test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i.sol); [test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_patch.sol](test/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_publicUpdateRewritesImpactAndRewards` (control, original code) | PASS: baseline impact 20, rewritten impact 90, 90 reward units minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; impacts stay 0; reward balance stays 0 |
| `test_patched_untrustedCallerCannotUpdateImpact` | PASS: a direct call to the old selector by an outside account fails; dataset impact stays 20 after the weight change |
| `test_patched_mintAndClaimStillWork` | PASS: the mint path records 20 / 80, a later weight change leaves 20, and `claimDataset` pays 20 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `ServiceNft`. "Go to the fix" stops on the first `updateImpact` call, which now reverts.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i_exp
forge test -vvv
```

## Sources

- [AuditVault finding #61824](https://github.com/Auditware/AuditVault/blob/main/findings/61824-h-03-public-servicenftupdateimpact-call-leads-to-cascading-i.md)
- [Code4rena Virtuals report](https://code4rena.com/reports/2025-04-virtuals-protocol)

*Reference: Code4rena Virtuals finding H-03, curated by AuditVault.*
