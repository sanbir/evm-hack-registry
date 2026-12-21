# Etherspot — an attacker installs their session key and claims the escrow

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/access-control/missing-auth

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership_exp.sol](test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.md -->
<!-- date: 2025-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the attacker claims **1,000** the victim escrowed under a session key |
| **Protocol** | Etherspot `CredibleAccountModule` |
| **Vulnerable code** | `enableSessionKey` sets `sessionKeyToWallet[sessionKey] = msg.sender` with no existing-owner check |
| **Bug class** | Anyone can take over a live session key and claim its locked tokens |
| **Finding** | Shieldify — Credible Account Module, July 2025 · C-02 · id 61404 |
| **Report** | [Etherspot-CredibleAccountModule-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.md) |
| **Status** | Fixed by reverting when `sessionKeyToWallet[sessionKey]` is already set. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`enableSessionKey` ends with `sessionKeyToWallet[sessionKey] = msg.sender`. It does not check that another wallet already owns that key. Locks are stored by session key, and `claim` pays whoever that mapping names.

1. The victim enables the key and escrows **1,000**. The mapping points at the victim.
2. The attacker calls `enableSessionKey` for the same key with amount 0. The mapping now points at the attacker. The escrow stays.
3. `claim` sees the attacker as the owner and transfers **1,000** to them.

## The vulnerable code

Pre-fix tail of `enableSessionKey`:

```solidity
if (amount > 0) {
    Token(token).transferFrom(msg.sender, address(this), amount);
    _locks[sessionKey].push(LockedToken(token, amount, 0));
}
// @> VULN: any caller becomes the owner, even when another wallet already registered this key
sessionKeyToWallet[sessionKey] = msg.sender;
```

`claim` then requires only `msg.sender == sessionKeyToWallet[sessionKey]` and transfers the unpaid locks. The fixed enable reverts with `SessionKeyOwned` when the mapping is already non-zero. The attacker's call reverts, their `claim` reverts `NotOwner`, and the victim can still claim the **1,000**.

## Root cause

Ownership of a session key is a single slot overwritten by every successful enable. The escrow is keyed by the session key, not by the wallet that deposited it, so the new owner can claim the old deposit.

## Preconditions

- A victim has enabled a session key and the module holds their tokens. Here that is **1,000**.
- The attacker knows the session key address and calls `enableSessionKey` for it. They pass amount 0, so they do not need a balance.
- `claim` pays the address currently stored in `sessionKeyToWallet`.

## Attack walkthrough

1. Mint **1,000** to the victim. The victim approves the module and enables the key. The module's balance is **1,000** and the owner is the victim.
2. The attacker enables the same key with amount 0. `sessionKeyToWallet` becomes the attacker.
3. The attacker calls `claim`. The module transfers **1,000** to them. The victim's balance and the module's balance are both 0.

Control: the second `enableSessionKey` reverts `SessionKeyOwned`. The attacker's `claim` reverts `NotOwner`. The module still holds **1,000**. A claim from the victim pays the victim **1,000**.

## Diagrams

```mermaid
flowchart TD
  A["Victim escrows 1000 under their session key"] --> B["Attacker calls enableSessionKey for that same key"]
  B --> C["sessionKeyToWallet now points at the attacker"]
  C --> D["claim pays the 1000 escrow to the attacker"]
```

## Impact

The attacker takes **1,000** the victim locked. The victim is no longer the owner, so they cannot claim or recover the session through the module. Any later deposit recorded on that session key is payable to whoever overwrote the mapping.

## Remediation

Before the assignment, revert if `sessionKeyToWallet[sessionKey]` is already set. Shieldify's fix is that check. Do not let a second caller replace the wallet that deposited the locks.

## Sources

- [AuditVault finding 61404](https://github.com/Auditware/AuditVault/blob/main/findings/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.md)
- [Shieldify Credible Account Module review, July 2025](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md)
- [CredibleAccountModule.sol @ d4774db](https://github.com/etherspot/etherspot-modular-accounts/blob/d4774db9f544cc6f69000c55e97627f93fe7242b/src/modules/validators/CredibleAccountModule.sol) `enableSessionKey` around line 144

### Taxonomy

- `vuln/access-control/missing-owner-check`
- `vuln/access-control/missing-auth`

## Fix

**Reject enableSessionKey when the session key is already mapped to a wallet.** `enableSessionKey` now reverts with `SessionKeyAlreadyExists` when `sessionKeyToWallet[sessionKey]` is already set, before any tokens are pulled or the caller is stored as the owner. Storage layout and the external interface stay the same; the only additions are the new error and that check. This is the uniqueness check Etherspot shipped ([commit bbbbf946](https://github.com/etherspot/etherspot-modular-accounts/commit/bbbbf94613b481f829e7e50904b676ee12bedc62)).

```diff
     error InvalidValidUntil();
+    error SessionKeyAlreadyExists(address sessionKey);
     error NotOwner();
...
         if (validUntil == 0 || validUntil <= validAfter) revert InvalidValidUntil();
+        if (sessionKeyToWallet[sessionKey] != address(0)) revert SessionKeyAlreadyExists(sessionKey);
         if (amount > 0) {
             Token(token).transferFrom(msg.sender, address(this), amount);
             _locks[sessionKey].push(LockedToken(token, amount, 0));
         }
-        // FIX: if (sessionKeyToWallet[sessionKey] != address(0)) revert();
         // @> VULN: any caller becomes the owner, even when another wallet already registered this key
         sessionKeyToWallet[sessionKey] = msg.sender;
```

**Why it stops the exploit.** The victim still enables the key and escrows 1,000, and `sessionKeyToWallet[sessionKey]` is stored as the victim. The attacker's later `enableSessionKey` of the same key then hits the new check and reverts with `SessionKeyAlreadyExists`. `sessionKeyToWallet` is not overwritten, `claim` from the attacker reverts `NotOwner`, the module still holds 1,000, and the victim can still claim that 1,000.

**Provenance.** Shieldify recommended reverting when `sessionKeyToWallet[sessionKey]` is already set. Etherspot shipped that check with the named error `CredibleAccountModule_SessionKeyAlreadyExists`. The PoC uses the reduced error name `SessionKeyAlreadyExists`. The write-up Status line already names this check; the patch applies the protocol's shipped form. `CredibleAccountModuleFixed` is left as the original control.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.sol](patch/src/test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership.sol); [test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership_patch.sol](test/61404-c-02-unauthorized-session-key-takeover-via-missing-ownership_patch.sol) runs the same `Exploit` against it. The control is the original PoC test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_claims_victim_escrow` (control, original code) | PASS: attacker overwrites the owner and claims 1,000; victim balance 0, module balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `SessionKeyAlreadyExists`; after the victim escrows 1,000, the attacker enable reverts, attacker `claim` reverts `NotOwner`, the module keeps 1,000, and the victim claims 1,000 |
| `test_patched_ownerCanStillEnableAndClaim` (honest flow) | PASS: first enable escrows 1,000, the owner claims 1,000, and a different session key still enables |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the uniqueness check that now reverts the attacker's `enableSessionKey`.

