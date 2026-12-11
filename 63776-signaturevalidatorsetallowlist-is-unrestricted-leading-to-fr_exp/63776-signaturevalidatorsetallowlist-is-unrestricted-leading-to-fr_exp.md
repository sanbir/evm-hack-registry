# Remora — unrestricted `SignatureValidator::setAllowlist` enables free `buyTokenOCP`

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/auth/allowlist-spoof · vuln/logic/free-mint

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_exp.sol](test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `sector/stable` · `sector/staking` · genome: `missing-modifier` · `direct-drain` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any address can call `setAllowlist` on `TokenBank`, install a malicious allowlist, self-sign `buyTokenOCP`, and drain central-token inventory for free |
| **Protocol** | [Remora Dynamic Tokens](https://github.com/remora-projects/remora-dynamic-tokens) |
| **Vulnerable code** | `SignatureValidator::setAllowlist` (inherited by `TokenBank`) — external, no access control |
| **Bug class** | Missing access control on allowlist mutation → signature-authority spoof → free mint |
| **Finding** | Cyfrin — Remora Dynamic Tokens v2.1, 2025-10-22 · #63776 · reporter **0xStalin** |
| **Report** | [Cyfrin Remora report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.md) |
| **Status** | Audit finding — fixed at commit `cc447da`. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `SignatureValidator.setAllowlist` is `external` with **no** `restricted` / onlyOwner guard.
2. `TokenBank` inherits it, so anyone can point the bank at a `MaliciousAllowlist` whose `isSigner` returns true for the attacker.
3. The attacker signs a `BuyToken` digest and calls `buyTokenOCP` — the off-chain-payment path skips stablecoin transfer.
4. HARM: the entire central-token inventory is transferred to the attacker for free.

---

## The vulnerable code

```solidity
function setAllowlist(address allowlist_) external {
    if (allowlist_ == address(0)) revert InvalidAddress();
    if (allowlist != allowlist_) {
        allowlist = allowlist_; // @> VULN: unrestricted
        emit AllowlistSet(allowlist_);
    }
}
```

**Fix:** make `_setAllowlist` internal and expose an external `restricted` wrapper on `TokenBank`.

---

## Root cause

Authorization for off-chain-payment buys is entirely delegated to `allowlist.isSigner(signer)`. Making the allowlist pointer world-writable collapses that trust root.

---

## Preconditions

- `TokenBank` holds central-token inventory.
- Attacker can deploy a contract and call `setAllowlist`.

---

## Attack walkthrough

1. Deploy `MaliciousAllowlist(attackerSigner)`.
2. Call `tokenBank.setAllowlist(malicious)`.
3. Sign `BuyToken(investor, token, amount)` with the attacker key.
4. Call `buyTokenOCP` — inventory moves to the investor with no payment.

---

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant TB as TokenBank
    participant MAL as MaliciousAllowlist
    participant INV as Inventory

    A->>MAL: deploy isSigner always true for A
    A->>TB: setAllowlist(MAL)
    Note over TB: unrestricted setter
    A->>TB: buyTokenOCP self-signed
    TB->>MAL: isSigner(A) true
    TB->>INV: transfer free tokens to A
```

---

## Impact

Complete drain of remaining central tokens via free `buyTokenOCP`. Same primitive can abuse `ReferralManager` bonuses.

---

## Fix

**Make the allowlist setter internal and expose it only through a restricted wrapper.**
SignatureValidator's setter becomes the internal `_setAllowlist`, and TokenBank's external
`setAllowlist` is a wrapper carrying the `restricted` modifier. In this reduction `restricted`
checks the caller against a constant `REMORA_ADMIN` (standing for the account Remora's
AccessManager authorizes) and reverts with AccessManaged's `AccessManagedUnauthorized(caller)`.
Nothing else changes: no storage variable is added (a constant takes no slot), and the constructor,
`buyTokenOCP` and the external interface are the same. This is Cyfrin's recommended fix; Remora
fixed the issue in commit `cc447da` and Cyfrin verified that `setAllowlist` is now restricted.

```diff
     error InsufficientInventory();
+    error AccessManagedUnauthorized(address caller); // FIX: the revert of OZ AccessManaged's `restricted`
 
     event AllowlistSet(address allowlist);
 
+    /// @dev FIX: the Remora admin, the only caller the AccessManager authorizes for setAllowlist.
+    address internal constant REMORA_ADMIN = 0x000000000000000000000000000000000000AD01;
+
+    /// @dev FIX: reduction of AccessManaged's `restricted` (the authority grants only REMORA_ADMIN).
+    modifier restricted() {
+        if (msg.sender != REMORA_ADMIN) revert AccessManagedUnauthorized(msg.sender);
+        _;
+    }
+
 ...
-    /// @notice UNRESTRICTED — any caller may point TokenBank at a malicious allowlist.
-    /// @dev Faithful reduction of SignatureValidator.setAllowlist (external, no modifier).
-    function setAllowlist(address allowlist_) external {
-        // FIX: make this internal (_setAllowlist) and expose an external restricted wrapper
+    /// @notice FIX: TokenBank's external setAllowlist is a `restricted` wrapper.
+    function setAllowlist(address allowlist_) external restricted {
+        _setAllowlist(allowlist_);
+    }
+
+    /// @dev FIX: SignatureValidator's setter is now internal (`_setAllowlist`).
+    function _setAllowlist(address allowlist_) internal {
         if (allowlist_ == address(0)) revert InvalidAddress();
         if (allowlist != allowlist_) {
-            allowlist = allowlist_; // @> VULN: setAllowlist is unrestricted — attacker swaps in MaliciousAllowlist
+            allowlist = allowlist_;
             emit AllowlistSet(allowlist_);
         }
     }
```

**Why it stops the exploit.** The attack needs its first call, `bank.setAllowlist(mal)`, to install
an allowlist whose `isSigner` trusts the attacker's key. With the fix that call reverts with
`AccessManagedUnauthorized(Exploit)` before `_setAllowlist` runs. The bank's allowlist stays unset,
so `verifySignature` would reject the self-signed `buyTokenOCP` coupon with `InvalidSignature`; the
investor receives 0 CTR instead of 10,000 and the bank keeps all 10,000. The admin can still install
the real allowlist, and coupons signed by the real Remora signer still buy tokens.

**Provenance.** Cyfrin's recommendation (in the
[AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.md)):
make `setAllowlist` an internal `_setAllowlist` and have TokenBank expose it as an external
function with the `restricted` modifier. Remora fixed it in commit
[cc447da](https://github.com/remora-projects/remora-dynamic-tokens/commit/cc447da9fca1a997ffbb34f4d099be8f7dce7133)
and Cyfrin verified that `setAllowlist` is now restricted. The Remora repository is not public (the
commit link returns 404), so the commit's exact code could not be read; the patch applies the
recommended shape that the fix review confirms. One deviation: the PoC's reduced TokenBank has no
AccessManager authority and is deployed by the `Exploit` contract itself, so an owner set to the
deployer would be the attacker. `restricted` is therefore reduced to a check against a constant
admin address instead of an AccessManager `canCall` lookup.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.sol](patch/src/test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.sol);
[test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_patch.sol](test/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the investor holds all 10,000 CTR, the bank holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AccessManagedUnauthorized(Exploit)`; allowlist unset, investor 0 CTR, bank keeps 10,000; the self-signed coupon alone reverts `InvalidSignature` |
| `test_patched_adminSetsAllowlistAndSignedBuyWorks` (functionality) | PASS: the admin installs a real allowlist, a Remora-signed coupon buys 2,500 CTR (bank 7,500 left); the attacker's coupon reverts `InvalidSignature` and a random caller's `setAllowlist` reverts `AccessManagedUnauthorized` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed TokenBank. "Go to the fix" stops on the `restricted` check that
rejects the attacker's `setAllowlist` call.

---

## Sources

- [AuditVault finding #63776](https://github.com/Auditware/AuditVault/blob/main/findings/63776-signaturevalidatorsetallowlist-is-unrestricted-leading-to-fr.md)
- [Cyfrin Remora Dynamic Tokens v2.1](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md)
- Fix: [remora-dynamic-tokens@cc447da](https://github.com/remora-projects/remora-dynamic-tokens/commit/cc447da9fca1a997ffbb34f4d099be8f7dce7133)
