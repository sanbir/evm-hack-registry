# Biconomy Nexus: enable-mode signature can be replayed

> **Vulnerability classes:** `vuln/auth/signature-replay`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC pulled from the account after the owner uninstalled the module |
| **Vulnerable contract** | `Account._getEnableModeDataHash` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Enable-mode digest omits userOpHash |

## TL;DR

The enable-mode digest is `keccak256(abi.encode(MODULE_ENABLE_MODE_TYPE_HASH, module, keccak256(initData)))`. It does not include the user operation hash. The owner signs that digest once. After they uninstall the module, a second user operation with a different hash still validates, reinstalls the module, and the module's `onInstall` transfers the 1000 USDC that arrived in between.

## The vulnerable code

```solidity
digest = _hashTypedData(
    keccak256(abi.encode(MODULE_ENABLE_MODE_TYPE_HASH, module, keccak256(initData))) // @> VULN: userOpHash is not in the enable-mode digest, so one signature installs the module again
);
```

The type string is `ModuleEnableMode(address module,bytes32 initDataHash)`, matching the pre-fix Nexus hash. The recommended fix adds `userOpHash` (and the module type) to the struct, so the entry-point nonce that already binds a user operation also binds the enable-mode signature.

## Preconditions

- The owner has installed a validator that accepts a digest it has signed.
- The signed payload names a module whose `onInstall` calls `execute` and sends the account's tokens to a fixed recipient.
- The owner uninstalls that module. Later, 1000 USDC is credited to the account.
- A bundler submits a new user operation that carries the old enable-mode signature and a different userOpHash.

## Attack walkthrough

1. The owner signs the digest of the module and the recipient init data. The signature is used once.
2. The first enable installs the module. The account is empty, so nothing moves. The owner uninstalls it.
3. 1000 USDC is minted to the account.
4. The same signature and init data are submitted with a new userOpHash. The digest is unchanged, so the validator still accepts it.
5. The module is installed again and `execute` sends the 1000 USDC to the caller.
6. The control hashes `userOpHash` into the struct. The second user operation reverts and the 1000 USDC stays on the account.

## Diagrams

```mermaid
flowchart TD
    A["Owner signs module plus init data once"] --> B["First user operation installs the module"]
    B --> C["Owner uninstalls it"]
    C --> D["1000 USDC arrives on the account"]
    D --> E["VULN: digest ignores the new userOpHash"]
    E --> F["Same signature reinstalls the module"]
    F --> G["onInstall sends the 1000 USDC to the caller"]
    E --> H["Control binds userOpHash into the digest"]
    H --> I["Second user operation reverts and the funds stay"]
```

## Impact

The account owner removed the module and then received 1000 USDC. The old enable-mode signature installs that module again and the module transfers all 1000 USDC to the caller. The owner did not sign the second user operation.

## Fix

**Bind userOpHash into the enable-mode signature digest.** `_getEnableModeDataHash` now
hashes `moduleType` and `userOpHash` with the module and the init-data hash, and
`enableMode` passes the user operation hash it already receives. Storage layout and the
rest of the account interface stay the same; `preview` takes the userOpHash so a signer
can compute the digest the account will check. This is the fix Biconomy shipped
([Nexus PR 112, commit 9b0ce25](https://github.com/bcnmy/nexus/commit/9b0ce25484e82f152aab1259b6de92f906b3d771)).

```diff
     bytes32 public constant MODULE_ENABLE_MODE_TYPE_HASH =
-        keccak256("ModuleEnableMode(address module,bytes32 initDataHash)");
+        keccak256("ModuleEnableMode(address module,uint256 moduleType,bytes32 userOpHash,bytes32 initDataHash)");
...
-    function _getEnableModeDataHash(address module, bytes calldata initData) internal view returns (bytes32 digest) {
+    function _getEnableModeDataHash(address module, bytes calldata initData, bytes32 userOpHash) internal view returns (bytes32 digest) {
         digest = _hashTypedData(
-            keccak256(abi.encode(MODULE_ENABLE_MODE_TYPE_HASH, module, keccak256(initData))) // @> VULN: userOpHash is not in the enable-mode digest, so one signature installs the module again
+            keccak256(abi.encode(MODULE_ENABLE_MODE_TYPE_HASH, module, uint256(2), userOpHash, keccak256(initData))) // FIX: bind moduleType and userOpHash so one signature cannot install the module again
         );
     }
 
-    function preview(address module, bytes calldata initData) external view returns (bytes32) {
-        return _getEnableModeDataHash(module, initData);
+    function preview(address module, bytes calldata initData, bytes32 userOpHash) external view returns (bytes32) {
+        return _getEnableModeDataHash(module, initData, userOpHash);
     }
...
     function enableMode(address module, bytes calldata initData, bytes calldata sig, bytes32 userOpHash) external {
-        userOpHash;
-        bytes32 digest = _getEnableModeDataHash(module, initData);
+        bytes32 digest = _getEnableModeDataHash(module, initData, userOpHash);
+        // userOpHash is bound into the digest above, so a later user operation cannot reuse this signature
         require(
             validator.isValidSignatureWithSender(address(this), digest, sig) == 0x1626ba7e, "EnableModeSigError"
         );
```

**Why it stops the exploit.** The owner still signs once, now over the digest for `HASH_A`.
The first enable matches that digest and installs the module. After the uninstall and the
1000 USDC mint, the replay calls `enableMode` with the same signature and `HASH_B`. The
digest is different, `isValidSignatureWithSender` does not return `0x1626ba7e`, and
`enableMode` reverts `EnableModeSigError`. The module is not reinstalled and `execute`
never runs. Because `run()` is one call, the revert also unwinds the mint, so the patched
Playground run ends with profit 0.

**Provenance.** Spearbit recommended signing over `userOpHash`. Biconomy shipped that in
PR 112 (commit 9b0ce25): the type hash covers module, moduleType, userOpHash and
initDataHash. This reduction has no module-type argument, so the patch uses the constant
`2` already used by the PoC's `AccountFixed` control. `Exploit.run()` now calls
`preview(..., HASH_A)` so the honest first enable still matches the signature; the replay
still submits that same signature under `HASH_B`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy.sol](patch/src/test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy.sol);
[test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy_patch.sol](test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_replays_enable_mode_signature` (control, original code) | PASS: the same signature reinstalls the module and the attacker receives 1000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `EnableModeSigError`; attacker balance 0, module not installed |
| `test_patched_enableModeStillWorks` (honest enable still works) | PASS: `HASH_A` installs, uninstall clears, replay under `HASH_B` leaves 1000 USDC on the account, a fresh `HASH_B` signature installs again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed account. "Go to the fix" stops on the signature check that
now reverts `EnableModeSigError`.

## How to reproduce

```bash
cd 43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy_exp
forge test -vv
```

`test_exploit_replays_enable_mode_signature` asserts the module is reinstalled and the account balance is 0. `test_control_user_op_hash_stops_replay` asserts the bound digest rejects the second hash and the attacker is paid nothing.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Biconomy-Spearbit-Security-Review-October-2024.pdf
- Pre-fix hash: https://github.com/Cyfrin/2024-07-biconomy/blob/d2adadc0f3105eb789329eb3c958472638692a2d/contracts/base/ModuleManager.sol
