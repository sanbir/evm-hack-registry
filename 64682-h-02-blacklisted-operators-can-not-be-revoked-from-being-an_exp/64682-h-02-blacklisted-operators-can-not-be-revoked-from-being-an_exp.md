# Shiny sRWA — blacklisted operators cannot be revoked and can steal NFTs

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** lang/solidity · platform/shieldify · severity/high · sector/nft · sector/rwa · genome: broken-logic · direct-drain · account-ownership

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Victim NFTs stolen after operator is blacklisted because revoke reverts and the operator re-approves an unblacklisted attacker |
| **Protocol** | Shiny sRWA |
| **Bug class** | setApprovalForAll reverts on blacklisted operator even for approved=false; approve still usable by blacklisted operators |
| **Finding** | Shieldify Security (H-02) · #64682 |
| **Report** | https://github.com/shieldify-security/audits-portfolio-md/blob/main/Shiny-Security-Review.md |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

setApprovalForAll reverts on blacklisted operator even for approved=false; approve still usable by blacklisted operators

**HARM:** Victim NFTs stolen after operator is blacklisted because revoke reverts and the operator re-approves an unblacklisted attacker

---

## Root cause

setApprovalForAll reverts on blacklisted operator even for approved=false; approve still usable by blacklisted operators

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
sequenceDiagram
    participant U as Victim
    participant R as sRWA
    participant O as Blacklisted router
    participant A as Attacker
    U->>R: setApprovalForAll router true
    Note over R: admin blacklists router
    U->>R: setApprovalForAll router false
    R-->>U: revert Blacklisted
    O->>R: approve attacker tokenId
    A->>R: transferFrom victim attacker
    R-->>A: NFT stolen
```

## Impact

Victim NFTs stolen after operator is blacklisted because revoke reverts and the operator re-approves an unblacklisted attacker

## Fix

**Let owners revoke blacklisted operators and stop blacklisted callers from approving.**
`setApprovalForAll` now refuses only a new grant (`approved == true`) to a blacklisted operator,
so a revocation always goes through, and `approve` reverts when `msg.sender` is blacklisted.
These are the two changes Shieldify recommended. Nothing else changes: no storage, no interface,
and the checks replace comment lines, so no line moves.

```diff
     function setApprovalForAll(address operator, bool approved) public virtual {
-        // Reverts for blacklisted operators even when approved==false (revocation).
-        // Victim cannot clear a blacklisted operator's approval.
-        // FIX: if (_isBlacklisted[operator] && approved == true) revert Blacklisted();
-        if (_isBlacklisted[operator]) revert Blacklisted(); // @> VULN: blocks revoke of blacklisted op
+        // FIX: only a new grant (approved == true) to a blacklisted operator is refused.
+        // Revoking (approved == false) always goes through, so an owner can remove
+        // an operator that the admin has blacklisted.
+        if (_isBlacklisted[operator] && approved) revert Blacklisted(); // FIX: revoke always allowed
         _setApprovalForAll(msg.sender, operator, approved);
     }
 
     function approve(address to, uint256 tokenId) public virtual {
-        // Blocks blacklisted `to`, but does NOT block blacklisted msg.sender —
-        // so a blacklisted operator can still re-approve an unblacklisted attacker.
-        // FIX: if (_isBlacklisted[msg.sender]) revert Blacklisted();
+        // FIX: a blacklisted caller (e.g. a blacklisted operator) can no longer hand
+        // out per-token approvals; a blacklisted `to` is still refused as before.
+        if (_isBlacklisted[msg.sender]) revert Blacklisted(); // FIX: block blacklisted callers
         if (_isBlacklisted[to]) revert Blacklisted();
         _approve(to, tokenId, msg.sender, true);
     }
```

**Why it stops the exploit.** The theft needs the router to stay an operator after it is
blacklisted. With the fix the victim's `setApprovalForAll(router, false)` passes the blacklist
check and clears the router's operator flag. The PoC's `run()` requires that revoke to fail, so it
reverts with `revoke should have been blocked`; no re-approval or `transferFrom` happens and the
victim keeps all 3 NFTs. The second change covers an owner who never revokes: the blacklisted
router's own `approve(attacker, tokenId)` now reverts `Blacklisted`, so it cannot hand the tokens
to a clean address.

**Provenance.** Shieldify's H-02 recommendation, both parts. The report marks H-02 as Fixed and
names a fixes-review commit (`55b0121`) in `ShinyUrban/SmartContracts`, but that repository is not
public, so the code Shiny shipped could not be checked; the patch follows the recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.sol](patch/src/test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.sol);
[test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an_patch.sol](test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker ends with 3 NFTs, victim with 0, the router is still its operator |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `revoke should have been blocked`; victim keeps tokens 1-3, attacker has 0, no per-token approvals |
| `test_patched_victimCanRevokeBlacklistedOperator` | PASS: the revoke succeeds, the router's `approve` reverts `Blacklisted`, the attacker's pull reverts `not approved` |
| `test_patched_blacklistedOperatorCannotDelegate` | PASS: without a revoke, the blacklisted router's `approve` still reverts `Blacklisted`; victim keeps 3 NFTs |
| `test_patched_approvalsStillWork` (functionality) | PASS: grant, operator approve, transfer and revoke work for a clean operator; granting or approving a blacklisted address still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `sRWA`. "Go to the fix" stops on the blacklist check that now lets
the revoke through.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.md)
- Report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Shiny-Security-Review.md
- Reduced source provenance: github.com/ShinyUrban/SmartContracts@f49b5db sRWA.sol
