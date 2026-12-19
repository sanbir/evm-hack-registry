# Phi — Exposed public _add/_removeCredIdPerAddress bricks victim sells

> **Vulnerability classes:** vuln/access-control/missing-visibility · vuln/dos/state-corruption

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_exp.sol](test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.md -->
<!-- date: 2024-08 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/nft` · `platform/code4rena` · `severity/high` · genome: `frozen-funds` · `permanent` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Public _removeCredIdPerAddress lets anyone strip a victim's credId list so their subsequent sell reverts and shares are frozen |
| **Protocol** | Phi |
| **Finding** | Code4rena — Phi, 2024-08 · #41091 |
| **Report** | [2024-08-phi](https://code4rena.com/reports/2024-08-phi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Public _removeCredIdPerAddress lets anyone strip a victim's credId list so their subsequent sell reverts and shares are frozen

See the vulnerable line marked `// @> VULN` in `test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.sol` and the
end-to-end `Exploit.run()` that asserts the harm.

---

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Attacker triggers vulnerable path]
    B --> C["Vulnerable line executes @> VULN"]
    C --> D[Harm asserted in run]
```

---

## Impact

Public _removeCredIdPerAddress lets anyone strip a victim's credId list so their subsequent sell reverts and shares are frozen

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.md)
- [Code4rena report](https://code4rena.com/reports/2024-08-phi)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).

## Fix

**Make the per-address cred-id helpers internal.** `_addCredIdPerAddress` and `_removeCredIdPerAddress` are `internal` instead of `public`. `buyShareCred` and `sellShareCred` still call them. The storage layout is unchanged, and the rest of the buy and sell interface is unchanged.

```diff
-    function _addCredIdPerAddress(uint256 credId_, address sender_) public {
+    function _addCredIdPerAddress(uint256 credId_, address sender_) internal {
         // Add the new credId to the array
         _credIdsPerAddress[sender_].push(credId_);
         // Store the index of the new credId
         _credIdsPerAddressCredIdIndex[sender_][credId_] = _credIdsPerAddressArrLength[sender_];
         // Increment the array length counter
         _credIdsPerAddressArrLength[sender_]++;
     }

     // Function to remove a credId from the address's list
-    function _removeCredIdPerAddress(uint256 credId_, address sender_) public {
+    function _removeCredIdPerAddress(uint256 credId_, address sender_) internal {
         // Check if the array is empty
         if (_credIdsPerAddress[sender_].length == 0) revert EmptyArray();

         // Get the index of the credId to remove
         uint256 indexToRemove = _credIdsPerAddressCredIdIndex[sender_][credId_];
         // Check if the index is valid
         if (indexToRemove >= _credIdsPerAddress[sender_].length) revert IndexOutofBounds();

         // Verify that the credId at the index matches the one we want to remove
         uint256 credIdToRemove = _credIdsPerAddress[sender_][indexToRemove];
-        // @> VULN: these helpers are PUBLIC — any caller can pass an arbitrary
-        // sender_ and strip / reorder that user's credId list, desyncing the
-        // index map so a later legitimate remove reverts WrongCredId/bounds.
-        // FIX: make both functions internal (only callable from buy/sell paths).
+        // FIX: these helpers are internal — only buyShareCred / sellShareCred
+        // can pass sender_. An outside call has no selector, so it cannot
+        // strip or reorder a user's credId list or desync the index map.
+        // A legitimate full sell still removes through this function.
         if (credId_ != credIdToRemove) revert WrongCredId();
```

The patched copy of the PoC's `Exploit` still sends the same `_removeCredIdPerAddress(uint256,address)` calldata. It goes through a one-function interface, because the patched contract no longer declares that function:

```diff
-        cred._removeCredIdPerAddress(CRED_ID, address(victim));
+        ICredHelpersV1(address(cred))._removeCredIdPerAddress(CRED_ID, address(victim));
```

```diff
+interface ICredHelpersV1 {
+    function _removeCredIdPerAddress(uint256 credId_, address sender_) external;
+}
```

**Why it stops the exploit.** The attack calls `_removeCredIdPerAddress(1, victim)` and pops credId 1 while the victim still holds 10 shares, so the later sell reverts. With the helpers internal, Cred has no function for that selector and no fallback. `run()` reverts with empty data on that call. The list still has one entry (credId 1) and the share balance is still 10. A later `sellAll` clears the shares to 0 and the list to 0.

**Provenance.** This is the mitigation in [Code4rena 2024-08-phi H-05](https://code4rena.com/reports/2024-08-phi): make both functions internal rather than public. ZaK3939 confirmed the finding ([issue 51](https://github.com/code-423n4/2024-08-phi-findings/issues/51)). The contest [`Cred.sol`](https://github.com/code-423n4/2024-08-phi/blob/main/src/Cred.sol) snapshot still declares both functions `public`, and no published Phi fix commit was found, so the patch follows the report. Some duplicate submissions suggested `private`. `internal` is what H-05 specifies; the only legitimate callers here are `buyShareCred` and `sellShareCred` in the same contract.

**Verified with Foundry.** The patched copy is
[patch/src/test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.sol](patch/src/test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.sol);
[test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_patch.sol](test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own `test_exploit`.

```bash
cd evm-hack-registry/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the strip leaves the victim holding 10 shares with `credCount` 0 |
| `test_legitimateSellWorksWithoutAttack` (original code, no attack) | PASS: an unmolested sell clears the 10 shares and the list |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; 10 shares and credCount 1 remain; a later `sellAll` clears both to 0 |
| `test_patched_honestBuyAndSellStillWork` | PASS: a repeat buy of cred 1 reaches 15 shares with one list entry; cred 2 is added; the old add and remove selectors fail and leave the list at 2; a partial sell leaves 12 shares; a full sell of cred 1 leaves cred 2; selling cred 2 empties the list |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the strip call, which now reverts with empty data.
