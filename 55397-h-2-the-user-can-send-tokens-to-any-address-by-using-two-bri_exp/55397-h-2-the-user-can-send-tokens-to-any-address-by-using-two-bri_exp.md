# THORWallet — Bridge path bypasses TITN transfer lock — send to any address

> **Vulnerability classes:** bridge-message-validation, access-roles, multi-tx

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_exp.sol](test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.md -->
<!-- date: 2025-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Transfer-lock invariant broken: bridge credits tokens to arbitrary recipient |
| **Protocol** | THORWallet |
| **Vulnerable code** | `Titn` (see `@>` in synthetic) |
| **Finding** | Code4rena · #55397 |
| **Report** | [https://code4rena.com/reports/2025-02-thorwallet](https://code4rena.com/reports/2025-02-thorwallet) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

Bridge path bypasses TITN transfer lock — send to any address. Harm demonstrated: **Transfer-lock invariant broken: bridge credits tokens to arbitrary recipient**.

---

## The vulnerable code

See `test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: Titn, BridgedUser).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Transfer-lock invariant broken: bridge credits tokens to arb"]
```

## Impact

Transfer-lock invariant broken: bridge credits tokens to arbitrary recipient

## Taxonomy

- bridge-message-validation, access-roles, multi-tx

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.md)
- [Code4rena report](https://code4rena.com/reports/2025-02-thorwallet)
- Reduced from: `code-423n4/2025-02-thorwallet contracts/Titn.sol _credit / transfer lock`

## Fix

**Require the bridge recipient to be the burned holder while transfers are locked.** While `isBridgedTokensTransferLocked` is true, `bridgeSend` requires `to == from` and otherwise reverts with `Must bridge to your own address`. This reduction burns the `from` argument, so the check is the stand-in for THORWallet's shipped rule that the destination must be the sender. Storage layout and the external interface are unchanged. This is the fix THORWallet shipped ([commit 059afd5](https://github.com/THORWallet/TGT-TITN-merge-contracts/commit/059afd5d9e87d0deb4fcd7f18c4f1cc53060703d)): `Titn._send` requires the destination to be the sender during the locked period, and still allows any recipient after the lock is cleared.

```diff
-    /// @dev Bridge credit (mint) — OFT _credit path; NO _validateTransfer on `to`.
-    ///      This is the bypass: tokens can be credited to ANY address.
+    /// @dev Bridge credit (mint) — OFT _credit path. The lock is enforced on
+    ///      bridgeSend, which rejects a locked send whose recipient is not the burned holder.
     function bridgeCredit(address to, uint256 amount) public {
-        // FIX: require(to == originalSender) or call _validateTransfer in credit path.
+        // Credit path left as the OFT _credit stand-in; bridgeSend holds the lock check.
         if (to == address(0)) to = address(0xdead);
-        balanceOf[to] += amount; // @> VULN: bridge mint skips _validateTransfer
+        balanceOf[to] += amount; // credit after bridgeSend accepted the recipient
         if (!isBridgedTokenHolder[to]) {
             isBridgedTokenHolder[to] = true;
         }
     }

-    /// @notice Two-hop bridge stand-in: burn from sender on "chain A", credit
-    ///         arbitrary `to` on "chain B" (same contract, two calls).
+    /// @notice Two-hop bridge stand-in: burn `from` on "chain A", credit `to`
+    ///         on "chain B". While locked, `to` must equal the burned holder.
     function bridgeSend(address from, address to, uint256 amount) external {
+        // Enforce bridging to the burned holder while transfers are locked (Titn._send).
+        if (isBridgedTokensTransferLocked) {
+            require(to == from, "Must bridge to your own address");
+        }
         // simulates OFT send: debit local, credit remote recipient
         balanceOf[from] -= amount;
-        // remote credit — unrestricted
+        // remote credit only after the locked-send recipient check
         bridgeCredit(to, amount);
     }
```

**Why it stops the exploit.** `run()` still sees user1's direct transfer to USER2 fail, and USER2's balance is still 0. The next call, `bridgeTo(USER2, 1e18)`, enters `bridgeSend(address(user1), USER2, 1e18)`. USER2 is not the burned holder, so the new require reverts with `Must bridge to your own address` before `bridgeCredit` runs. USER2 stays at 0, user1 keeps 1e18, and USER2 is not marked as a bridged holder. A third party calling `bridgeSend(holder, thirdParty, amount)` while the lock is on also reverts, so a locked holder's tokens cannot be placed at another address. A bridge whose recipient is the burned holder still succeeds, and a direct transfer to `transferAllowedContract` still succeeds while the lock is on.

**Provenance.** Code4rena recommended disabling `send` while the lock is set, or adding `_validateTransfer` to mint and burn. THORWallet instead restricted the OFT send recipient in [PR #4](https://github.com/THORWallet/TGT-TITN-merge-contracts/pull/4) ([commit 8b65b79](https://github.com/THORWallet/TGT-TITN-merge-contracts/commit/8b65b79609b819a5420ad783b642b284efa7d6fb), then [commit 059afd5](https://github.com/THORWallet/TGT-TITN-merge-contracts/commit/059afd5d9e87d0deb4fcd7f18c4f1cc53060703d)). Shipped `Titn._send` burns `msg.sender` and requires `_sendParam.to` to be that sender. This reduction's `bridgeSend` burns the `from` argument the caller chooses, so the equivalent check is `to == from`, with the shipped revert string. `bridgeCredit` is left as the `_credit` stand-in, matching the shipped fix, which did not change `_credit`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.sol](patch/src/test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri.sol); [test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_patch.sol](test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_patch.sol) runs the same `Exploit` against it. The control is the PoC's own [test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_exp.sol](test/55397-h-2-the-user-can-send-tokens-to-any-address-by-using-two-bri_exp.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bridge_bypasses_transfer_lock` (control, original code) | PASS: USER2 receives 1e18 via the bridge and user1's balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Must bridge to your own address`; USER2 stays at 0 and user1 keeps 1e18 |
| `test_patched_selfBridgeAndAllowedTransfer` (functionality) | PASS: self-bridge keeps 1e18, a third party cannot debit that holder while the lock is on, a transfer to the allowed contract moves 0.4e18, and after the lock is cleared a bridge to another address succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `bridgeSend` require that reverts because the recipient is not the burned holder.
