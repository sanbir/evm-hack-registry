# Clave: `executeTransactionFromOutside` pays 1000 twice from one nonce-0 signature

> **Vulnerability classes:** vuln/auth/signature-replay · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50017-h-01-executetransactionfromoutside-does-not-increment-the-no.md -->
<!-- date: 2024-11 -->

## Key info

| | |
|---|---|
| **Protocol** | Clave |
| **Finding** | Pashov H-01, AuditVault 50017 |
| **Vulnerable code** | `Wallet.executeTransactionFromOutside` |
| **Harm** | One owner signature for a 1000 transfer at nonce 0 pays 1000 and then pays 1000 again. The wallet nonce stays 0. The control increments nonce, rejects the second submission, and pays 1000 once |
| **Chain** | local synthetic |

## TL;DR

The outside execution recovers the signer of `keccak256(abi.encode(domain, nonce, to, amount))` and transfers the amount. It never writes `nonce`. The same 65-byte signature, precomputed from a key held for this reproduction, is accepted a second time and moves another 1000. The control does `nonce += 1` before the transfer, so the second submission of that signature reverts and the payee receives 1000 once.

## The vulnerable code

```solidity
function executeTransactionFromOutside(address to, uint256 amount, bytes calldata signature) external {
    bytes32 signedHash = keccak256(abi.encode(domain, nonce, to, amount));
    require(_recover(signedHash, signature) == SIGNER, "sig");
    // @> VULN: nonce stays unchanged, so this signed transfer can run again
    token.transfer(to, amount);
}
```

The report's `executeTransactionFromOutside` validates the signed hash and calls `_executeTransaction` without incrementing the wallet nonce. The fix is to increment `nonce` in that function, which is what the control does.

## Root cause

The digest includes the nonce, but the nonce storage is not updated on the outside path. A signature that was valid for nonce 0 is still valid after it has been used. An operator that later submits the same signed transaction executes it again.

## Preconditions

The signer is `0xA03ED8a2e824B880A3D0af7015E1480Be7E1b606`. The signature was produced offline with `cast wallet sign --no-hash` over `abi.encode(domain, 0, payee, 1000 ether)`. The vulnerable wallet's domain is 1 and its payee is `0xb0b`. It holds 2000. `run()` does not warp.

## Attack walkthrough

1. Fund the wallet with 2000.
2. Submit the nonce-0 signature. 1000 moves. Nonce is still 0.
3. Submit the same bytes again. Another 1000 moves. The payee holds 2000.
4. The control wallet, domain 2, accepts its own nonce-0 signature, increments nonce, and pays 1000.
5. The second control submission reverts. Its payee stays at 1000 and the wallet still holds the other 1000.

## Diagrams

```mermaid
flowchart TD
    A["Owner signs a 1000 transfer at nonce 0"] --> B["executeTransactionFromOutside recovers the signer"]
    B --> C["VULN: transfer 1000 and leave nonce at 0"]
    C --> D["The same signature is submitted again"]
    D --> E["Another 1000 moves, payee holds 2000"]
    E --> F["Control increments nonce before the transfer"]
    F --> G["Second submission reverts and only 1000 was paid"]
```

## Impact

The payee receives 2000 from one authorization of 1000. The extra 1000 is the replay. The control pays its payee 1000 and refuses the second submission.

## Fix

**Increment the wallet nonce in executeTransactionFromOutside before executing.** After the
signature check the function now does `nonce += 1`, before the transfer. Nothing else changes:
no new state, same storage layout, same interface. This is the fix Clave shipped: the fixes review
commit of the Pashov report adds `_incrementNonce(transaction.nonce);` right before
`_executeTransaction(transaction);` in `ClaveImplementation.executeTransactionFromOutside`
([bbc9b2e, ClaveImplementation.sol L199](https://github.com/Abstract-Foundation/clave-contracts/blob/bbc9b2e09c4dc213681c99534246b9d43545bd67/contracts/ClaveImplementation.sol#L199)).

```diff
     function executeTransactionFromOutside(address to, uint256 amount, bytes calldata signature) external {
         bytes32 signedHash = keccak256(abi.encode(domain, nonce, to, amount));
         require(_recover(signedHash, signature) == SIGNER, "sig");
-        // @> VULN: nonce stays unchanged, so this signed transfer can run again
+        nonce += 1; // FIX: consume the nonce before executing, so the signed digest cannot match again
         token.transfer(to, amount);
     }
```

**Why it stops the exploit.** The signed digest includes `nonce`. The first submission still
pays the 1000 the owner signed for, but it moves `nonce` from 0 to 1. The replay's digest is
then built with nonce 1, the nonce-0 signature recovers a different address, and the `require`
fails with `sig`. That revert unwinds `run()`, so the payee ends with 0 instead of 2000 and
the wallet's nonce stays 0.

**Provenance.** Pashov's recommendation was to increment the nonce inside
`executeTransactionFromOutside`; Clave did that in the fixes review commit
[bbc9b2e](https://github.com/Abstract-Foundation/clave-contracts/tree/bbc9b2e09c4dc213681c99534246b9d43545bd67)
named in the report. This PoC's `Wallet` keeps the nonce as a plain counter, so
`_incrementNonce(transaction.nonce)` becomes `nonce += 1`, placed in the same spot (after
validation, before execution). It replaces the VULN comment line, so no line numbers move.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no.sol](patch/src/test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no.sol);
[test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no_patch.sol](test/50017-h-01-executetransactionfromoutside-does-not-increment-the-no_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sameSignaturePaysTwice` (control, original code) | PASS: one signature pays 1000 twice, payee holds 2000, nonce stays 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `sig`; payee 0; replaying the signature directly pays 1000 once, then reverts with `sig` and the wallet keeps the other 1000 |
| `test_patched_signedTransferStillExecutes` (functionality) | PASS: owner-signed transfers on two patched wallets each pay 1000 and advance nonce to 1; a non-owner signature is rejected without changing nonce |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wallet. "Go to the fix" stops on the signature check that rejects
the replayed signature.

## How to reproduce

```bash
cd 50017-h-01-executetransactionfromoutside-does-not-increment-the-no_exp
forge test -vv
```

`run()` does not warp. The vulnerable payee ends at 2000. The control payee ends at 1000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/50017-h-01-executetransactionfromoutside-does-not-increment-the-no.md
- Pashov Clave review (2 November 2024): https://github.com/pashov/audits/blob/master/team/md/Clave-security-review_2024-11-02.md
