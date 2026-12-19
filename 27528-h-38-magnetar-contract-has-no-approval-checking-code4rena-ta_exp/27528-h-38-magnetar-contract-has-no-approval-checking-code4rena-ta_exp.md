# Tapioca DAO — Magnetar has no approval checking (position drain)

> **Vulnerability classes:** vuln/direct-drain · vuln/missing-modifier · vuln/access-roles

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.sol](test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any caller drains a victim's YieldBox shares via Magnetar after the victim approved Magnetar for helper UX |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) — omnichain money market |
| **Vulnerable code** | `Magnetar.withdrawToChain` — no operator / msg.sender check on `from` |
| **Bug class** | Missing authorization on periphery helper |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27528 · reporter **carrotsmuggler** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.md) |
| **Status** | Audit finding — confirmed |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Users approve Magnetar on YieldBox so helpers can manage positions.
2. `withdrawToChain(from=victim, receiver=attacker)` has no operator check.
3. YieldBox only sees Magnetar as approved operator → full drain.

## The vulnerable code

```solidity
function withdrawToChain(..., address from, address receiver, uint256 amount, ...) external {
    // @> VULN: no check that msg.sender is approved operator of `from`
    yieldBox.withdraw(assetId, from, receiver, amount, share);
}
```

**Fix:** `require(operators[from][msg.sender] || msg.sender == from);` on every Magnetar entry that acts for `from`.

## Root cause

Magnetar relies on YieldBox approvals granted *to Magnetar itself*, not on a per-caller operator map. Any third party can invoke helpers with a victim `from`.

## Attack walkthrough

1. Victim deposits 1000 USDO into YieldBox and `setApprovalForAll(Magnetar, true)`.
2. Attacker calls `withdrawToChain(from=victim, receiver=attacker, amount=1000)`.
3. Attacker holds 1000 USDO; victim YieldBox balance is 0.

## Diagrams

```mermaid
sequenceDiagram
  participant Victim
  participant YB as YieldBox
  participant Mag as Magnetar
  participant Attacker
  Victim->>YB: deposit + approve Magnetar
  Attacker->>Mag: withdrawToChain from=Victim
  Mag->>YB: withdraw from=Victim to=Attacker
  YB-->>Attacker: full USDO balance
```

## Impact

Direct theft of any asset a user approved Magnetar to manage (YieldBox shares, market positions via the same pattern).

## Taxonomy

- genome: liquidation-logic, direct-drain, liquidation-underwater, vote-delegation-loop
- sector: bridge, governance, lending, stable, staking
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #27528](https://github.com/Auditware/AuditVault/blob/main/findings/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from [Tapioca-DAO/tapioca-bar-audit](https://github.com/Tapioca-DAO/tapioca-bar-audit) Magnetar withdraw path (contest code)

## Fix

**Require the caller to be the YieldBox owner in `withdrawToChain`.** The function now reverts unless `msg.sender` is `from`. Storage layout and the external signature are unchanged. YieldBox still only sees Magnetar as the approved operator; the new check is what stops a third party from supplying the victim as `from`.

```diff
-    /// @dev Verbatim reduction of the blamed path: no msg.sender / operator check.
+    /// @dev Caller must be `from` (MagnetarV2._checkSender). YieldBox still sees Magnetar.
     function withdrawToChain(
         uint256 assetId,
         address from,
         address receiver,
         uint256 amount,
         uint256 share
     ) external {
-        // @> VULN: no check that msg.sender is approved operator of `from`.
-        // Any caller can drain `from`'s YieldBox shares because YieldBox only
-        // sees Magnetar (this contract) as the approved operator.
-        // FIX: require(operators[from][msg.sender] || msg.sender == from);
+        // FIX: only the position owner may pull `from`'s shares. YieldBox sees
+        // Magnetar as the approved operator, so this is the check that was missing.
+        // MagnetarV2._checkSender: the caller must be `from`.
+        require(msg.sender == from, "MagnetarV2: operator not approved");
         yieldBox.withdraw(assetId, from, receiver, amount, share);
     }
```

**Why it stops the exploit.** The exploit calls `withdrawToChain` with `from` set to the victim and `receiver` set to itself. Magnetar is the victim's YieldBox operator, so the old code withdrew all 1000 USDO. The new `require` fails first: the caller is the exploit contract, not the victim. `run()` reverts with `MagnetarV2: operator not approved`. YieldBox still holds 1000000000000000000000 wei of USDO and the attacker's token balance stays 0.

**Provenance.** [H-38](https://github.com/code-423n4/2023-07-tapioca-findings/issues/1019) (sponsor confirmed) says to add approval checks on every Magnetar function that acts for a caller-supplied `from`. The audited `MagnetarV2` already had that check as `_checkSender` — `require(_from == msg.sender, "MagnetarV2: operator not approved")` — and used it on some entries, not on `withdrawToChain`. The comment in the vulnerable reduction (`operators[from][msg.sender] || msg.sender == from`) is not that helper: market `updateOperator` approves Magnetar itself. The 2024 rewrite also lets `cluster.isWhitelisted` callers through. That allowlist is not in this patch. This reduced contract has no Cluster, and the exploit deploys Magnetar, so a caller list would not be the check.

**Verified with Foundry.** The patched copy is
[patch/src/test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.sol](patch/src/test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.sol);
[test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta_patch.sol](test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta_patch.sol)
runs the same `Exploit` against it. The original test is the control.

```bash
cd 27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_drains_victim_via_magnetar` (control, original code) | PASS: attacker receives 1000 USDO (`1000000000000000000000` wei); victim YieldBox balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MagnetarV2: operator not approved`; victim shares stay `1000000000000000000000`, attacker tokens stay 0 |
| `test_patched_ownerWithdrawsOwnShares` (owner withdraw still works) | PASS: a stranger's `withdrawToChain` reverts and moves nothing; the owner withdraws 1000 USDO back (`1000000000000000000000` wei) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Magnetar. "Go to the fix" stops on the `require(msg.sender == from)` that reverts.
