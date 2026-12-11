# Tapioca DAO — mintBBLendXChainSGL compose data.user not bound — force-lend victim

> **Vulnerability classes:** missing-modifier, direct-drain, account-ownership

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u_exp.sol](test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Whitelisted USDO compose forces lend of victim tokens into Magnetar |
| **Protocol** | Tapioca DAO |
| **Vulnerable code** | `MagnetarMintXChainModule` (see `@>` in synthetic) |
| **Finding** | Code4rena · #32312 |
| **Report** | [https://code4rena.com/reports/2024-02-tapioca](https://code4rena.com/reports/2024-02-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

mintBBLendXChainSGL compose data.user not bound — force-lend victim. Harm demonstrated: **Whitelisted USDO compose forces lend of victim tokens into Magnetar**.

---

## The vulnerable code

See `test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: Cluster, MockERC20, MagnetarAssetXChainModule, USDO, MagnetarMintXChainModule).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Whitelisted USDO compose forces lend of victim tokens into M"]
```

## Impact

Whitelisted USDO compose forces lend of victim tokens into Magnetar

## Taxonomy

- missing-modifier, direct-drain, account-ownership

## Fix

**Require the compose payload's user to be the caller in mintBBLendXChainSGL.** `mintBBLendXChainSGL()`
now reverts with `Magnetar_UserMismatch` unless `lendData.user`, the account the chain-B lend will pull
tokens from, is the account that started the call. Nothing else changes: same storage layout, same
interface, and Magnetar's whitelist check on the receiving side is left as it was. This is the fix
Tapioca shipped ([tapioca-periph commit 3d38855](https://github.com/Tapioca-DAO/tapioca-periph/pull/223/commits/3d38855c34bac2518bdf58e6a78b64b1c0e78438)).

```diff
     function mintBBLendXChainSGL(address /*initiator*/, DepositAndSendForLockingData memory lendData)
         external
     {
-        // FIX: require(lendData.user == msg.sender, "user mismatch");
+        require(lendData.user == msg.sender, "Magnetar_UserMismatch"); // FIX: compose user must be the caller
         // Cross-chain compose delivery (same-chain simulation via USDO).
-        usdo.deliverCompose(lendData); // @> VULN: compose data.user not bound to initiator
+        usdo.deliverCompose(lendData); // compose data.user is now bound to the caller (line 123)
     }
```

**Why it stops the exploit.** The attack works because the whitelisted USDO delivers whatever
`DepositAndSendForLockingData` the initiator put in the compose message, and Magnetar's
`_checkSender` lets a whitelisted caller act for any `data.user`. With the fix the attacker can no
longer put the victim in that payload: `run()` asks for a lend with `user = 0x5151` (the victim) while
`msg.sender` is the Exploit contract, so the call reverts with `Magnetar_UserMismatch` before USDO is
reached. The victim keeps all 100 tokens and its unused 100-token allowance, Magnetar receives
nothing and no position is booked in the victim's name.

**Provenance.** The warden recommended checking that the compose `data.user` equals the function's
own `data.user`; Tapioca did exactly that in commit 3d38855 (linked by the sponsor on duplicate issue
[#124](https://github.com/code-423n4/2024-02-tapioca-findings/issues/124)):
`if (lendData.user != data.user) revert Magnetar_UserMismatch();`, where `data.user` has already passed
`_checkSender(data.user)`. This reduction has no outer `data.user` and no `_checkSender` on the
chain-A side, so the check binds `lendData.user` to `msg.sender`, which is the account `_checkSender`
authenticates for a non-whitelisted caller. The custom error becomes a revert string, as the reduction
already does for `Magnetar_NotAuthorized`. The commit's other hunks (receiver checks on withdraw and
unwrap paths in other Magnetar modules, for related findings) are left out. The upstream repository is
no longer public (the link above returns 404); the same commit is readable in a
[fork of `tapioca-periph`](https://github.com/tredesboi/tapioca-periph/commit/3d38855c34bac2518bdf58e6a78b64b1c0e78438). As the warden notes, this
closes this entry point only: any other path that lets a user choose a compose message executed by a
whitelisted contract needs the same binding.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.sol](patch/src/test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.sol);
[test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u_patch.sol](test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_compose_user_mismatch_drains_victim` (control, original code) | PASS: victim's 100 tokens pulled into Magnetar, 100-token position booked in the victim's name |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Magnetar_UserMismatch`; victim keeps 100 tokens and its allowance, Magnetar holds 0, no position |
| `test_patched_userCanLendOwnTokens` (functionality) | PASS: a user naming itself lends 40 tokens through USDO; Magnetar books a 40-token position for that user, the victim is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new check in `mintBBLendXChainSGL()`,
which reverts before USDO delivers the compose message.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.md)
- [Code4rena report](https://code4rena.com/reports/2024-02-tapioca)
- Reduced from: `Tapioca-DAO/tapioca-periph MagnetarMintXChainModule.mintBBLendXChainSGL`
