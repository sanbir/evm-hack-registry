# Molecule: a permissive executor rebinds RootValidator and drains the account

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding.md -->
<!-- date: 2026-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 ETH moved out of the OnChainLab after its validator binding is overwritten |
| **Vulnerable contract** | `RootValidator.onInstall` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Permissionless install writes a caller-supplied validator binding |

## TL;DR

`RootValidator.onInstall` is the only writer of `ecdsaValidatorStorage[msg.sender].onchainlab`. It trusts the first 20 bytes of calldata and it does not refuse a second write. An installed executor that can make the account call an arbitrary target asks the account to call `onInstall` with the attacker's `FakeSigner`. `execute` then accepts the attacker as the signer and transfers the account's 5 ETH. The fixed install requires the bound address to be `msg.sender` and reverts once the binding is already set, so the same call leaves the 5 ETH in place.

## Background

Cyfrin's May 2026 Molecule Onchainlab review, reported by Kage. The root validator is documented as permanent. The install path is the binding that `validateUserOp` later reads. Molecule fixed it in commit `33db38b`.

## The vulnerable code

```solidity
function onInstall(bytes calldata _data) external payable {
    address payable onchainlab = payable(address(bytes20(_data[0:20])));
    // @> VULN: stores the caller-supplied address with no self-binding and no already-initialized guard
    ecdsaValidatorStorage[msg.sender].onchainlab = onchainlab;
    emit RootValidatorRegistered(onchainlab);
}
```

The recommended guard, from the report, rejects a short payload, requires `onchainlab == msg.sender`, and reverts with `AlreadyInitialized` on a second write.

## Root cause

The storage key is `msg.sender`, and the value is untrusted calldata. Any call the account itself makes into `onInstall` overwrites the account's binding. A permissive executor turns that into a third-party action. After the write, signature checks recover the signer of the attacker's contract.

## Preconditions

- The account already bound itself to its own address and holds 5 ETH.
- An executor that anyone can invoke is installed on the account.
- The attacker deploys a contract whose `signer()` returns the attacker.

## Attack walkthrough

1. A direct `execute` of 5 ETH reverts. The binding still points at the account, whose signer is the original owner.
2. The executor makes the account call `onInstall(abi.encodePacked(FakeSigner))`.
3. The binding becomes the fake signer. `FakeSigner.signer()` is the attacker.
4. `execute` now transfers the 5 ETH to the attacker. The account balance is 0.
5. The control uses the self-bind and already-initialized checks. The hijack reverts and the account still holds 5 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Account holds 5 ETH and a correct validator binding"] --> B["Executor makes the account call onInstall"]
    B --> C["VULN stores FakeSigner with no self-bind check"]
    C --> D["execute accepts the attacker as signer"]
    D --> E["5 ETH moves to the attacker and the account is empty"]
    B --> F["Control reverts because the payload is not msg.sender"]
    F --> G["Control account keeps the 5 ETH"]
```

## Impact

The attacker receives 5 ETH that the account held. The original owner can no longer pass the signature check. The binding survives because nothing in this path clears `ecdsaValidatorStorage`. The control leaves the full 5 ETH on the account.

## Remediation

Require `_data.length >= 20`, require the decoded address to equal `msg.sender`, and revert if `ecdsaValidatorStorage[msg.sender].onchainlab` is already set.

## Fix

**Make RootValidator.onInstall a set-once self-binding.** `onInstall` now rejects a payload
shorter than 20 bytes, requires the bound address to be `msg.sender`, and reverts with
`AlreadyInitialized` when the caller already has a binding. Nothing else changes: the
`ecdsaValidatorStorage` layout, the `onInstall` signature and the event stay as they were; only
three custom errors are added. This is the fix Molecule shipped
([onchainlabs commit 33db38b](https://github.com/moleculeprotocol/onchainlabs/commit/33db38b)).

```diff
     mapping(address => EcdsaValidatorStorage) public ecdsaValidatorStorage;
     event RootValidatorRegistered(address indexed onchainlab);
+    error InvalidInstallData(uint256 length);
+    error InstallSenderMismatch(address caller, address bound);
+    error AlreadyInitialized(address smartAccount);
 
     function bound(address account) external view returns (address) {
         return ecdsaValidatorStorage[account].onchainlab;
     }
 
     function onInstall(bytes calldata _data) external payable {
+        if (_data.length < 20) revert InvalidInstallData(_data.length);
         address payable onchainlab = payable(address(bytes20(_data[0:20])));
-        // @> VULN: stores the caller-supplied address with no self-binding and no already-initialized guard
+        if (onchainlab != msg.sender) revert InstallSenderMismatch(msg.sender, onchainlab); // FIX: self-binding
+        if (ecdsaValidatorStorage[msg.sender].onchainlab != address(0)) {
+            revert AlreadyInitialized(msg.sender); // FIX: the binding is set once
+        }
         ecdsaValidatorStorage[msg.sender].onchainlab = onchainlab;
         emit RootValidatorRegistered(onchainlab);
     }
```

**Why it stops the exploit.** The attack needs the account, routed through the permissive
executor, to overwrite its own binding with the attacker's `FakeSigner`. In the patched
validator the payload must name the caller, so `onInstall(abi.encodePacked(FakeSigner))` from the
account reverts with `InstallSenderMismatch` before the storage write. `executeFromExecutor`
turns that into `inner` and `run()` reverts: the binding is still the account, `execute` still
checks the original owner, and the account keeps its 5 ETH (the attacker gets 0). Even a payload
naming the account itself is refused, because the account already bound itself at deployment.
The account's own first install, made from its constructor with its own address, still passes.

**Provenance.** Molecule's fix commit 33db38b ("seal RootValidator binding against rebinding",
verified by Cyfrin) adds exactly the three checks Cyfrin recommended. The patch copies those lines
verbatim. In the real code `AlreadyInitialized` comes from the `IModule` interface; the PoC's
`RootValidator` does not inherit it, so the error is declared next to the two new ones. The
commit's other changes (gas snapshots, the determinism manifest, tests) are not part of the
contract fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding.sol](patch/src/test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding.sol);
[test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding_patch.sol](test/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rebinds_root_validator_and_drains_account` (control, original code) | PASS: binding becomes `FakeSigner`, 5 ETH moves to the attacker, account balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inner`; binding still the account, account keeps 5 ETH, attacker gets 0 |
| `test_patched_rebindRejectedWithProtocolErrors` (direct rebinds) | PASS: `InstallSenderMismatch` for a foreign address, `AlreadyInitialized` for a second self-bind, `InvalidInstallData(4)` for a 4-byte payload |
| `test_patched_installAndOwnerExecuteStillWork` (functionality) | PASS: a new account binds itself at deployment; a stranger's `execute` reverts with `sig`, the owner moves 2 of 5 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed validator. "Go to the fix" stops on the self-binding check in
`onInstall` that now reverts.

## How to reproduce

```bash
cd 65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding_exp
forge test -vv
```

`test_exploit_rebinds_root_validator_and_drains_account` asserts a 5 ETH attacker balance and an empty account. `test_control_self_bind_and_initialized_guard_keep_the_balance` asserts the rebind reverts and the account still holds 5 ETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65952-rootvalidatoroninstall-permissionless-and-lacks-self-binding.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-05-12-cyfrin-molecule-onchainlab-v2.0.md
- Fix: https://github.com/moleculeprotocol/onchainlabs/commit/33db38b
