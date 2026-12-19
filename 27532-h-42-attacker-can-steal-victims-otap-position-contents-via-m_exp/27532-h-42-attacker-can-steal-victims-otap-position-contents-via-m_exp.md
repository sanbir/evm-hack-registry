# Tapioca DAO — steal oTAP contents via Magnetar exit/unlock

> **Vulnerability classes:** vuln/missing-modifier · vuln/direct-drain · vuln/vote-delegation-loop

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.sol](test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — two-step Magnetar call steals unlocked tOLP shares after victim approves oTAP |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `MagnetarMarketModule._exitPositionAndRemoveCollateral` — caller-controlled user/targets |
| **Bug class** | Missing msg.sender==user + untrusted external targets |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27532 · reporter **Ack** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.md) |
| **Status** | Confirmed by Tapioca |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Victim approves Magnetar for oTAP so they can exit via the helper.
2. Attacker exits victim oTAP with a fake unlock target (no-op).
3. Attacker unlocks real tOLP with `user=attacker` → receives locked shares.

## The vulnerable code

```solidity
// @> VULN: transfers victim oTAP without msg.sender==user
OTAP(oTapAddress).safeTransferFrom(user, address(this), tokenId, "0x");
// ...
// @> VULN: unlock target and user are caller-controlled
TOLP(unlockData.target).unlock(tOLPId, singularity, user);
```

**Fix:** require `user == msg.sender`; whitelist exit/unlock targets.

## Root cause

Multi-flag helper trusts all addresses and the `user` parameter once ERC721 approval exists for Magnetar.

## Attack walkthrough

1. Step1: exit=true, unlock=true, fake unlock target, user=victim.
2. Step2: exit=false, unlock=true, real tOLP, user=attacker.
3. Attacker holds 1000 share tokens; victim gets nothing.

## Diagrams

```mermaid
sequenceDiagram
  participant Victim
  participant Mag as Magnetar
  participant oTAP
  participant tOLP
  participant Attacker
  Victim->>oTAP: approve Magnetar
  Attacker->>Mag: exit+fake unlock user=Victim
  Mag->>oTAP: transferFrom Victim
  Attacker->>Mag: unlock real tOLP user=Attacker
  Mag->>tOLP: unlock to Attacker
  tOLP-->>Attacker: shares
```

## Impact

Theft of twAML-locked oTAP position contents (YieldBox shares behind tOLP).

## Taxonomy

- genome: missing-modifier, direct-drain, vote-delegation-loop
- sector: governance, lending, nft, staking
- severity: high
- platform: code4rena

## Fix

**Require the caller to be the account being exited or unlocked.** `exitPositionAndRemoveCollateral` reverts unless `user` is `msg.sender`. The function's arguments and the contract's storage layout are unchanged.

```diff
    ) external {
+        require(user == msg.sender, "Magnetar: not authorized");
        uint256 tOLPId = 0;
        if (data.exitData.exit) {
            require(data.exitData.oTAPTokenID > 0, "Magnetar: oTAPTokenID 0");
```

**Why it stops the exploit.** `run()`'s first call passes the victim as `user` while the exploit contract is `msg.sender`. The new check reverts with `Magnetar: not authorized` before `safeTransferFrom` and before either `unlock`. The victim still owns oTAP 1, the 1000 shares stay locked in tOLP, and the attacker's share balance stays 0.

**Provenance.** This is the authorization check recommended in [Code4rena 2023-07 Tapioca H-42](https://github.com/code-423n4/2023-07-tapioca-findings/issues/936) (finding 27532). Tapioca confirmed that issue. The later Magnetar rewrite enforces the same condition in `_checkSender`, with an extra allowance for a Cluster-whitelisted caller. This reduction has no Cluster. The recommendation also says not to accept arbitrary targets; a target allowlist stored on this module would be chosen by the exploit that deploys it, so it is not part of the patch. The patch is not a caller denylist.

**Verified with Foundry.** The patched copy is [patch/src/test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.sol](patch/src/test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.sol). [test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m_patch.sol](test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m_patch.sol) runs the same `Exploit` against it. The control is the original test.

```bash
cd 27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_steal_otap_shares_via_magnetar` (control, original code) | PASS: attacker balance equals 1000 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Magnetar: not authorized`; oTAP stays with the victim; 1000 shares stay locked |
| `test_patched_ownerExitUnlocksSharesToSelf` (owner exit and unlock) | PASS: the owner receives 1000 shares and the oTAP is consumed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the `user == msg.sender` check that reverts.

## Sources

- [AuditVault finding #27532](https://github.com/Auditware/AuditVault/blob/main/findings/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from MagnetarMarketModule._exitPositionAndRemoveCollateral
