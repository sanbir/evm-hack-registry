# Term Finance: a zero signature authenticates as address(0) and withdraws 1,000 tokens

> **Vulnerability classes:** vuln/auth/signature-validation

> **Reproduction:** local synthetic, no fork. `authenticate` is the audited body. A 65-byte zero signature and `user = address(0)` pass, and the vault sends 1,000 tokens. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1,000 tokens move with no private key |
| **Protocol** | Term Finance — `Authenticator.authenticate` |
| **Vulnerable code** | `return ecrecover(check, v, r, s) == termAuth.user` with no zero check |
| **Bug class** | `ecrecover` of an invalid signature returns `address(0)` |
| **Finding** | Sigma Prime, Term Finance contracts, April 2023 · TRM-07 |
| **Report** | [sigp/public-audits term1 review](https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf) |

## Root cause

`ecrecover` returns `address(0)` when the signature is invalid. The audited function treats that as success whenever `termAuth.user` is also `address(0)`:

```solidity
return ecrecover(check, v, r, s) == termAuth.user;
```

A 65-byte buffer of zeros decodes to `v = 0`, `r = 0`, `s = 0`. That is not a signature from any key. `ecrecover` returns `address(0)`, the comparison is true, and the nonce is consumed so the call looks like a normal authentication. The vault then transfers 1,000 tokens to the caller.

## Attack path

```mermaid
flowchart TD
    A["Vault holds 1,000 tokens"] --> B["Caller builds a 65-byte zero signature"]
    B --> C["termAuth.user is address 0 and nonce is 1"]
    C --> D["withdraw asks authenticate to check the signature"]
    D --> E["ecrecover returns address 0 and matches the user"]
    E --> F["Vault transfers 1,000 tokens to the caller"]
    F --> G["Caller holds 1,000 tokens and the vault is empty"]
```

## PoC

```bash
cd 26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s_exp
forge test -vv
```

The exploit asserts the attacker balance is `1_000 ether` and the vault balance is 0. The control authenticator reverts with `InvalidSignature` when `ecrecover` returns `address(0)`. The same withdraw moves nothing, and the 1,000 tokens stay in the vault.

## Remediation

Reject a zero recovery address before comparing it to the claimed user:

```solidity
address recovered = ecrecover(check, v, r, s);
if (recovered == address(0)) revert InvalidSignature();
return recovered == termAuth.user;
```

Sigma Prime retested commit `e883f0e` and the function now reverts with `InvalidSignature`.

## Fix

**Revert when ecrecover returns the zero address.** `authenticate` stores the `ecrecover` result and reverts with `InvalidSignature` when that address is zero, then compares it to `termAuth.user`. No state variable is added, and the `authenticate` signature is unchanged. This is the check Sigma Prime recorded on retest of commit `e883f0e` ([term1 review](https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf)).

```diff
     error NonceAlreadyUsed(uint256 nonce);
+    error InvalidSignature();

         bytes32 check = keccak256(
             abi.encodePacked(header, keccak256(abi.encodePacked(termAuth.nonce, termAuth.user)))
         );
-        // @> VULN: a zero ecrecover matches termAuth.user when that user is address(0)
-        return ecrecover(check, v, r, s) == termAuth.user;
+        address recovered = ecrecover(check, v, r, s);
+        if (recovered == address(0)) revert InvalidSignature();
+        return recovered == termAuth.user;
```

**Why it stops the exploit.** The attack passes a 65-byte zero signature with `termAuth.user` set to `address(0)`. `ecrecover` returns `address(0)`, and the new check reverts with `InvalidSignature` before the comparison. `withdraw` does not transfer. The caller receives 0 tokens and the vault keeps its 1,000. The nonce write inside `authenticate` rolls back with the revert.

**Provenance.** Sigma Prime's retest of commit `e883f0e` says `authenticate` reverts with `InvalidSignature` when `ecrecover` returns 0. That commit is absent from the public `term-finance-contracts` history; the authenticator was later removed. The patch follows the retest description. `AuthenticatorFixed` in this file already has the same check and is left unchanged. Nonces remain one shared mapping; the per-user nonce change from that commit is TRM-08, a separate finding.

**Verified with Foundry.** The patched copy is
[patch/src/test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s.sol](patch/src/test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s.sol);
[test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s_patch.sol](test/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_signature_moves_1000_tokens` (control, original code) | PASS: attacker balance 1,000 tokens, vault balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `InvalidSignature`; vault keeps 1,000 tokens, attacker balance 0; `Exploit.run()` reverts the same way |
| `test_patched_signedWithdrawPaysTheSigner` (functionality) | PASS: a real signature pays the signer 1,000 tokens; nonce replay reverts `NonceAlreadyUsed`; a mismatched user leaves 500 tokens in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed authenticator. "Go to the fix" stops on the zero-address check that reverts with `InvalidSignature`.

## References

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/26297-no-checks-for-non-zero-output-address-when-using-ecrecover-s.md
- Report: https://github.com/sigp/public-audits/blob/master/reports/term-finance/term1/review.pdf
