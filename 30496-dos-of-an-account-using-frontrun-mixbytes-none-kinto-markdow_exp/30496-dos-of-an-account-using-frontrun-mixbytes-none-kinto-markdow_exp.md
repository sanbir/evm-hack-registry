# Kinto: a front-run leaves 1000 stuck in a wallet with no timestamp

> **Vulnerability classes:** vuln/dos/griefing · vuln/data/uninitialized

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Kinto |
| **Finding** | MixBytes Kinto, AuditVault 30496 |
| **Vulnerable code** | `KintoWalletFactory.deployContract` |
| **Harm** | The owner's withdraw reverts. 1000 tokens stay in the wallet. walletTs is 0. The control sets walletTs and the same withdraw pays 1000 |
| **Chain** | local synthetic |

## TL;DR

`deployContract` is a KYC-gated CREATE2 of arbitrary bytecode. It does not set `walletTs`. A caller deploys the owner's wallet init code at salt 7. `createAccount` sees `code.length > 0` and returns that address without writing `walletTs`. 1000 tokens minted to the wallet cannot be withdrawn: the later call reverts on `walletTs == 0`. Creating the account first sets `walletTs` to the block timestamp, and the same withdraw pays the owner 1000.

## The vulnerable code

```solidity
function deployContract(uint256 amount, bytes memory bytecode, bytes32 salt) external returns (address deployed) {
    require(isKYC(msg.sender), "KYC required");
    require(amount == 0, "amount");
    // @> VULN: CREATE2 may be a KintoWallet and walletTs is never written
    deployed = _create2(salt, bytecode);
}

function createAccount(address owner_, uint256 salt) external returns (address ret) {
    require(isKYC(owner_), "KYC required");
    ret = getAddress(owner_, salt);
    if (ret.code.length > 0) {
        return ret;
    }
    ret = _create2(bytes32(salt), walletInitCode(owner_));
    walletTs[ret] = block.timestamp;
}
```

`withdraw` then requires `factory.getWalletTimestamp(address(this)) != 0`. After the front-run that value is 0, so the call reverts and the balance stays 1000.

## Root cause

Wallet deployment and wallet registration are different paths. CREATE2 of the wallet bytecode occupies the salt, and the path that would have stored `walletTs` is skipped because the code is already there.

## Preconditions

The caller and the owner both pass the KYC check. The init code is the wallet constructor for this owner, token, and factory. Salt is 7. No timestamp change is required. Both calls happen in one transaction; the front-run is just the earlier call.

## Attack walkthrough

1. `deployContract` CREATE2s the wallet. See [output.txt](output.txt). `walletTs` stays 0.
2. `createAccount` hits the existing code and returns.
3. 1000 tokens are minted to the wallet.
4. The owner's `withdraw(1000)` reverts.
5. The wallet balance is 1000.
6. The control calls `createAccount` on a fresh factory. `walletTs` is non-zero. `withdraw` returns true and the owner holds 1000.

## Diagrams

```mermaid
flowchart TD
    A["KYC caller deployContract at salt 7"] --> B["CREATE2 deploys the wallet"]
    B --> C["walletTs stays 0"]
    C --> D["createAccount sees code and returns"]
    D --> E["1000 tokens are sent to the wallet"]
    E --> F["Owner withdraw reverts"]
    F --> G["1000 remains in the wallet"]
```

## Impact

The owner cannot withdraw. 1000 tokens are stuck. Recovery that depends on a registered wallet does not run, because `walletTs` is 0. The control withdraw succeeds and the owner receives 1000.

## Remediation

Reject wallet init code inside `deployContract`, or set `walletTs` when `createAccount` finds the wallet already deployed.

## Fix

**Reject this factory's wallet init code in deployContract.** `deployContract` now calls a new
`_preventCreationBytecode` check before CREATE2. It reads the `factory_` constructor argument out
of the submitted bytecode and reverts when it is this factory. `createAccount`, the storage layout
and the external interface are unchanged. This is the check Kinto shipped
([kinto-core commit 296b98d](https://github.com/KintoXYZ/kinto-core/commit/296b98d13b5e3fbb6d2e4c6883c0fab174b5fc22)),
adapted to this PoC's wallet layout.

```diff
     function deployContract(uint256 amount, bytes memory bytecode, bytes32 salt) external returns (address deployed) {
         require(isKYC(msg.sender), "KYC required");
         require(amount == 0, "amount");
-        // @> VULN: CREATE2 may be a KintoWallet and walletTs is never written
+        _preventCreationBytecode(bytecode); // FIX: wallets of this factory only come from createAccount
         deployed = _create2(salt, bytecode);
     }
@@
+
+    function _preventCreationBytecode(bytes memory bytecode) internal view {
+        // Prevent direct deployment of Wallet contracts bound to this factory
+        bytes memory walletCode = type(Wallet).creationCode;
+        if (bytecode.length >= walletCode.length + 96) {
+            // Third constructor argument of Wallet: the factory the wallet trusts
+            uint256 factoryArg;
+            uint256 offset = 0x20 + walletCode.length + 64;
+            assembly {
+                factoryArg := mload(add(bytecode, offset))
+            }
+            require(address(uint160(factoryArg)) != address(this), "Direct KintoWallet deployment not allowed");
+        }
+    }
 }
```

**Why it stops the exploit.** The front-run only works because `deployContract` can CREATE2 the
exact init code that `getAddress` hashes for the owner's wallet. That init code ends with
`abi.encode(owner, token, factory)`, and its third word is this factory, so the check reverts
with `Direct KintoWallet deployment not allowed` before CREATE2 runs. The whole `run()` unwinds:
salt 7 stays free, no wallet sits at the owner's address with `walletTs` 0, and no tokens get
stuck. The owner's own `createAccount` then deploys the wallet, sets `walletTs`, and the withdraw
pays the owner 1000. Other bytecode, including a `Wallet` bound to a different factory (which can
never land on this factory's `getAddress`), still deploys.

**Provenance.** MixBytes recommended not allowing `KintoWallet` accounts to be created through
`deployContract`, and marks the finding fixed in kinto-core commit `296b98d`. There,
`deployContract` goes through `_preventCreationBytecode`, which extracts the beacon address from
the `SafeBeaconProxy` init code and reverts with the same message if it is the factory's beacon.
The PoC's `Wallet` is a plain contract with no beacon. The argument that binds it to this factory
is `factory_`, so the patch checks that word instead. An earlier attempt in commit `11d2848`
compared the first 4 bytes of the bytecode with a hash of the creation code, which does not match
real init code. The patch does not use that version.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.sol](patch/src/test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.sol);
[test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow_patch.sol](test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_frontrun_leaves_1000_stuck` (control, original code) | PASS: `walletTs` 0, withdraw fails, 1000 stuck in the wallet |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Direct KintoWallet deployment not allowed`; no code at the owner's wallet address, 0 tokens there; the owner's `createAccount` then sets `walletTs` and the withdraw pays 1000 |
| `test_patched_createAccountThenWithdraw` (functionality) | PASS: `createAccount` registers the wallet, withdraw pays the owner 1000 |
| `test_patched_deployContractStillDeploysOtherContracts` (functionality) | PASS: a token contract deploys at its CREATE2 address and works |
| `test_patched_foreignWalletStillDeployable` (functionality) | PASS: a `Wallet` bound to another factory still deploys |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the require in
`_preventCreationBytecode` that rejects the wallet's init code.

## How to reproduce

```bash
cd 30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Kinto/README.md#3-dos-of-an-account-using-frontrun
- Factory: https://github.com/KintoXYZ/kinto-core/blob/f7dd98f66b9dfba1f73758703b808051196e740b/src/wallet/KintoWalletFactory.sol
- Repo: KintoXYZ/kinto-core@f7dd98f66b9dfba1f73758703b808051196e740b
- Synthetic: [test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.sol](test/30496-dos-of-an-account-using-frontrun-mixbytes-none-kinto-markdow.sol)
