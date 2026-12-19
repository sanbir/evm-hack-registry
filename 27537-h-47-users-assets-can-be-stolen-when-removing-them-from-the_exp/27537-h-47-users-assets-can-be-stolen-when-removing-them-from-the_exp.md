# Tapioca DAO — FakeBigBang steals Singularity assets via unwhitelisted Magnetar repay

> **Vulnerability classes:** fake-account-substitution, direct-drain, account-ownership

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the_exp.sol](test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Victim Singularity assets drained to attacker via FakeBigBang YieldBox allowance |
| **Protocol** | Tapioca DAO |
| **Vulnerable code** | `Magnetar` (see `@>` in synthetic) |
| **Finding** | Code4rena · #27537 |
| **Report** | [https://code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

FakeBigBang steals Singularity assets via unwhitelisted Magnetar repay. Harm demonstrated: **Victim Singularity assets drained to attacker via FakeBigBang YieldBox allowance**.

---

## The vulnerable code

See `test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: MockYieldBox, Singularity, Magnetar, FakeBigBang).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Victim Singularity assets drained to attacker via FakeBigBan"]
```

## Impact

Victim Singularity assets drained to attacker via FakeBigBang YieldBox allowance

## Taxonomy

- fake-account-substitution, direct-drain, account-ownership

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.md)
- [Code4rena report](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from: `Tapioca-DAO/tapioca-periph-audit MagnetarMarketModule remove+repay path`

## Fix

**Require both markets to be registered before Magnetar approves them.** `exitPositionAndRemoveCollateral()` now calls `cluster.isWhitelisted(0, bigBang)` and the same check on the Singularity before `removeAsset` or `setApprovalForAll`. `Cluster` has no setter. Both market addresses are constants in `Magnetar`'s constructor body, so a deployment cannot choose them. `cluster` is appended after `yieldBox`. The exit function's arguments are unchanged, and the caller stays unrestricted.

```diff
+contract Cluster {
+    mapping(uint32 => mapping(address => bool)) private _whitelisted;
+
+    constructor(address singularity, address bigBang) {
+        if (singularity != address(0)) _whitelisted[0][singularity] = true;
+        if (bigBang != address(0)) _whitelisted[0][bigBang] = true;
+    }
+
+    function isWhitelisted(uint32 lzChainId, address target) external view returns (bool) {
+        return _whitelisted[lzChainId][target];
+    }
+}

+    address public constant REGISTERED_SINGULARITY = 0x5F3Afa681bcca1Ad2F1bE81e10B9e1Cb754DC3C4;
+    address public constant REGISTERED_BIGBANG = 0xBb00000000000000000000000000000000000001;

     constructor(MockYieldBox yb) {
         yieldBox = yb;
+        cluster = new Cluster(REGISTERED_SINGULARITY, REGISTERED_BIGBANG);
     }

     ) external {
+        require(cluster.isWhitelisted(0, bigBang), "BigBang market is not a valid market supported by the protocol");
+        require(cluster.isWhitelisted(0, address(singularity)), "Singularity market is not a valid market supported by the protocol");
+
         // 1. Remove assets from Singularity → received by Magnetar
```

**Why it stops the exploit.** `run()` still passes `FakeBigBang` as the repay market. That address was not registered, so the first `require` reverts with `BigBang market is not a valid market supported by the protocol` before any shares move. The victim keeps 1000 ether of Singularity shares, Singularity still holds those YieldBox shares, and the attacker, Magnetar, and `FakeBigBang` hold 0.

**Provenance.** This is the check recommended on [Code4rena issue #849](https://github.com/code-423n4/2023-07-tapioca-findings/issues/849): `penrose.isMarketRegistered` for both markets at the start of `_exitPositionAndRemoveCollateral`. The reduction has no Penrose, so the patch uses a `Cluster` and `cluster.isWhitelisted(0, target)`, the name already in the file's `// FIX:` comment and the name later Magnetar code uses. tapioca-periph is no longer public, so a shipped diff for this finding could not be checked. Both markets are constants in `Magnetar`'s constructor body. `Exploit` calls `new Magnetar(yieldBox)` and `run()` is the same call. There is no caller denylist.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.sol](patch/src/test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.sol);
[test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the_patch.sol](test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_fake_bigbang_steals_singularity_assets` (control, original code) | PASS: victim Singularity balance 0; attacker holds 1000 ether of YieldBox shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BigBang market is not a valid market supported by the protocol`; victim keeps 1000 ether of shares; attacker, Magnetar, and FakeBigBang hold 0 |
| `test_patched_registeredRepayPullsOnlyTheRepayment` (functionality) | PASS: a registered market repays 1 share; Magnetar keeps `1000 ether - 1`; the caller receives 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the BigBang registration `require` that reverts.
