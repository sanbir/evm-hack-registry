# AmpleEarn — unrestricted router allows unauthorized merkle root setting

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.md -->
<!-- date: 2025-12 -->

**AuditVault taxonomy:** lang/solidity · platform/pashov · severity/high · genome: missing-modifier · direct-drain · account-ownership

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 100 USDC payout pot stolen by forging designated-recipient merkle roots via an unrestricted router that is registered as payout manager |
| **Protocol** | AmpleEarn |
| **Bug class** | Router batchSetMerkleRootsStrict has no auth; vault setMerkleRoots authorizes msg.sender, which is the router when not routed through EVC |
| **Finding** | Pashov Audit Group (C-01) · #64041 |
| **Report** | https://github.com/pashov/audits/blob/master/team/md/AmpleEarn-security-review_2025-12-12.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Router batchSetMerkleRootsStrict has no auth; vault setMerkleRoots authorizes msg.sender, which is the router when not routed through EVC

**HARM:** 100 USDC payout pot stolen by forging designated-recipient merkle roots via an unrestricted router that is registered as payout manager

---

## Root cause

Router batchSetMerkleRootsStrict has no auth; vault setMerkleRoots authorizes msg.sender, which is the router when not routed through EVC

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant R as AmpleEarnRouter
    participant V as AmpleEarn vault
    A->>R: batchSetMerkleRootsStrict forged root
    R->>V: setMerkleRoots direct call
    Note over V: msg.sender is router which is payout manager
    A->>V: claimDesignated forged leaf
    V-->>A: USDC drained
```

## Impact

100 USDC payout pot stolen by forging designated-recipient merkle roots via an unrestricted router that is registered as payout manager

## Fix

**Check the router's own caller against the vault's payout-manager role.**
`batchSetMerkleRootsStrict()` now asks each target vault whether `msg.sender` is a payout
manager or the vault owner, the same rule `setMerkleRoots()` applies, and reverts with
`NotPayoutManagerRole` otherwise. The vault, the storage layout and the router's interface are
unchanged; the other changed lines are comments.

```diff
         payoutIds = new uint256[](params.length);
         for (uint256 i = 0; i < params.length; i++) {
-            // No authorization — any caller can set roots for any vault the
-            // router is a payout manager of. Fix: enforce msg.sender is an
-            // authorized operator, or route through EVC so vault sees real owner.
-            payoutIds[i] = AmpleEarn(params[i].vault).setMerkleRoots( // @> VULN: unrestricted router entry
+            // FIX: authorize the router's caller with the vault's own role check.
+            AmpleEarn vault = AmpleEarn(params[i].vault);
+            if (!vault.isPayoutManager(msg.sender) && msg.sender != vault.owner()) revert AmpleErrorsLib.NotPayoutManagerRole();
+            payoutIds[i] = AmpleEarn(params[i].vault).setMerkleRoots( // only reached for an authorized caller
                 params[i].totalTickets,
                 params[i].designatedRecipientsCount,
                 params[i].designatedRecipientsRoot,
```

**Why it stops the exploit.** The vault's check only ever sees the router as `msg.sender`, and
the router holds the payout-manager role, so before the fix any caller could store a root. Now
the router applies the role check to its own caller first: the Attacker contract is neither a
payout manager nor the owner (the owner helper is), so `batchSetMerkleRootsStrict` reverts with
`NotPayoutManagerRole` before `setMerkleRoots()` runs. No payout is created, the forged claim never
happens, and the vault keeps all 100 USDC; the attacker ends with 0. Payout managers and the owner
can still batch root updates through the router.

**Provenance.** Pashov's recommendation was to "enforce authorization inside
batchSetMerkleRootsStrict() or call the setMerkleRoots() through EVC"
([report](https://github.com/pashov/audits/blob/master/team/md/AmpleEarn-security-review_2025-12-12.md)).
The report marks the finding Resolved in fixes-review commit `18d3067` of `layer3xyz/ample-earn`,
but that repository is not public, so the shipped code could not be checked. The patch takes the
first option and reuses the vault's own rule, read through its public `isPayoutManager` and
`owner` getters. The reduction has no EVC, so the second option cannot be shown here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.sol](patch/src/test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.sol);
[test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set_patch.sol](test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the attacker sets a forged root through the router and takes the vault's 100 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotPayoutManagerRole`; no payout created, the vault keeps 100 USDC, the attacker has 0 |
| `test_patched_managerBatchSetAndClaimStillWork` (router still works) | PASS: a payout manager and the owner set roots through the router, the designated recipient claims 40 USDC, an outsider is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the router's new caller check,
which reverts before the vault is called.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.md)
- Report: https://github.com/pashov/audits/blob/master/team/md/AmpleEarn-security-review_2025-12-12.md
- Reduced source provenance: AmpleEarnRouter.batchSetMerkleRootsStrict (audited client sources as quoted in report)
