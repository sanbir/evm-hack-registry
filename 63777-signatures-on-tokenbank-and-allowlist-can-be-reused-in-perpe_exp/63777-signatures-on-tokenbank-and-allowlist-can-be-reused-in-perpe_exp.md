# Remora — `buyTokenOCP` signatures reusable forever (missing nonce)

> **Vulnerability classes:** vuln/signature/missing-nonce · vuln/auth/replay · vuln/logic/free-mint

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe_exp.sol](test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `sector/perpetuals` · `sector/stable` · genome: `missing-modifier` · `role-bypass` · `permit-fork-replay`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a single off-chain-payment signature can be replayed indefinitely to mint free tokens via `buyTokenOCP` |
| **Protocol** | [Remora Dynamic Tokens](https://github.com/remora-projects/remora-dynamic-tokens) |
| **Vulnerable code** | `TokenBank.verifySignature` — struct hash is `(investor, token, amount)` with no nonce / used-digest map |
| **Bug class** | Signature replay (missing nonce) |
| **Finding** | Cyfrin — Remora Dynamic Tokens v2.1, 2025-10-22 · #63777 · reporter **0xStalin** |
| **Report** | [Cyfrin Remora report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.md) |
| **Status** | Fixed at commit `4f73c1d`. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `buyTokenOCP` verifies an EIP-712-style `BuyToken(investor, token, amount)` signature and skips on-chain payment.
2. The hash **omits a nonce** and nothing marks the digest as used.
3. The same signature is submitted N times → N free token purchases.
4. HARM in the PoC: one signature buys 5 inventory tokens.

---

## The vulnerable code

```solidity
bytes32 structHash = keccak256(
    abi.encode(BUY_TOKEN_TYPEHASH, investor, token, amount)
); // @> VULN: no nonce
```

**Fix:** include and bump a per-investor nonce (or store used digests).

---

## Root cause

Off-chain-payment authorization is a pure function of static fields. Without a one-time nonce, each signature is a free mint coupon of unlimited use.

---

## Preconditions

- A valid authorized-signer signature for `(investor, token, amount)`.
- Sufficient TokenBank inventory.

---

## Attack walkthrough

1. Obtain one signed `BuyToken` for 1 unit.
2. Call `buyTokenOCP` with that signature five times.
3. Receive five free tokens; inventory is drained.

---

## Diagrams

```mermaid
flowchart LR
    SIG["One signed BuyToken coupon"] --> B1["buyTokenOCP #1"]
    SIG --> B2["buyTokenOCP #2"]
    SIG --> B3["buyTokenOCP #N"]
    B1 --> FREE["Free tokens"]
    B2 --> FREE
    B3 --> FREE
```

---

## Impact

Unbounded free mint of central tokens for the cost of a single off-chain signature. Same missing-nonce pattern on `AllowList` lets removed admins re-add themselves.

---

## Fix

**Sign a per-investor nonce into the BuyToken hash and use it up on each purchase.** `TokenBank`
gets a `nonces` mapping (appended after the last state variable), the `BuyToken` type and struct
hash include `nonces[investor]`, and `verifySignature` increments it while building the digest
(so it is no longer `view`). Nothing else changes: `buyTokenOCP` keeps its signature and the
purchase logic is as before. This is the fix Remora shipped for #63777
([commit 4f73c1d](https://github.com/remora-projects/remora-dynamic-tokens/commit/4f73c1de5e9b0beea6cdc0af3eb43bc4546ea203)),
applied to this PoC's reduced `TokenBank`.

```diff
     bytes32 public constant BUY_TOKEN_TYPEHASH =
-        keccak256("BuyToken(address investor, address token, uint256 amount)");
+        keccak256("BuyToken(address investor, address token, uint256 amount, uint256 nonce)"); // FIX: nonce in the signed type
 
     address public allowlist;
     MockCentralToken public immutable central;
     address public constant TOKEN_PLACEHOLDER = address(0xC2017A1);
     mapping(address => uint256) public purchased;
-    // NOTE: no mapping(bytes32 => bool) usedDigests — that is the bug.
+    mapping(address => uint256) public nonces; // FIX: per-investor nonce, appended after the last state variable
```

```diff
     function verifySignature(
         address signer,
         address investor,
         address token,
         uint256 amount,
         bytes memory signature
-    ) internal view returns (bool result) {
+    ) internal returns (bool result) {
         if (allowlist == address(0) || !IAllowlist(allowlist).isSigner(signer)) {
             return false;
         }
-        // @audit-issue => No nonce on the hash of the signature
-        // FIX: include a per-investor nonce (and bump it) or store used digests
-        // @> VULN marked on the hash line: digest omits nonce / is never marked used
-        bytes32 structHash = keccak256(abi.encode(BUY_TOKEN_TYPEHASH, investor, token, amount)); // @> VULN: no nonce
+        // FIX: the signed hash includes the investor's current nonce, and the nonce is used up
+        // here, so each BuyToken signature authorizes exactly one purchase. A rejected signature
+        // reverts buyTokenOCP, which also rolls the increment back.
+        bytes32 structHash = keccak256(abi.encode(BUY_TOKEN_TYPEHASH, investor, token, amount, nonces[investor]++)); // FIX: nonce bound in and consumed
```

**Why it stops the exploit.** The attack submits one signature five times. With the nonce in the
hash, a signature is valid only for the investor's current nonce, and accepting it moves the
nonce on, so the same bytes submitted again build a different digest that no longer recovers to
the signer and `buyTokenOCP` reverts with `InvalidSignature()`. The PoC's `Exploit` carries a
signature made for the old hash, which has no nonce at all, so on the patched code it already
fails on the first purchase: `run()` reverts with `InvalidSignature()`, the investor gets 0 CTR
and the bank keeps all 5. A signature made the patched way (nonce 0) buys 1 token once; its four
replays revert (second test below).

**Provenance.** Cyfrin's recommendation is to add a nonce to the signed hash. Remora replied
"Fixed at commit 4f73c1d" and Cyfrin verified that a nonce was added to the digest. The
`remora-dynamic-tokens` repository is not public (the commit link returns 404), and Cyfrin's
published PDF for this audit is an abbreviated summary without finding detail, so the shipped
code could not be read. The patch follows the described fix using OpenZeppelin's `_useNonce`
pattern (read and increment the nonce inside the struct hash). The finding also covers the same
missing nonce in `AllowList`; this PoC's `SimpleAllowlist` has no signature path, so only
`TokenBank` is patched here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.sol](patch/src/test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.sol);
[test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe_patch.sol](test/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: one signature submitted 5 times, the investor holds 5 CTR and `purchased` is 5 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidSignature()`; investor 0 CTR, bank keeps 5, nonce stays 0 |
| `test_patched_replayOfNoncedSignatureReverts` (replay of a nonce-0 signature) | PASS: the first purchase delivers 1 CTR and moves the nonce to 1; 4 replays revert with `InvalidSignature()`, the bank keeps 4 |
| `test_patched_honestPurchasesWithFreshNonces` (functionality) | PASS: two signatures over nonces 0 and 1 buy 2 + 3 CTR; nonce 2; a signature from a non-allowlisted key is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the struct hash that now
includes the investor's nonce; the signature check right after it fails.

---

## Sources

- [AuditVault finding #63777](https://github.com/Auditware/AuditVault/blob/main/findings/63777-signatures-on-tokenbank-and-allowlist-can-be-reused-in-perpe.md)
- [Cyfrin Remora Dynamic Tokens v2.1](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md)
- Fix: [remora-dynamic-tokens@4f73c1d](https://github.com/remora-projects/remora-dynamic-tokens/commit/4f73c1de5e9b0beea6cdc0af3eb43bc4546ea203)
