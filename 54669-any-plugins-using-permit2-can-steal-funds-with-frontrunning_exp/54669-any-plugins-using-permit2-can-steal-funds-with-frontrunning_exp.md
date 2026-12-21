# Sablier — a Permit2 signature that does not name the recipient is front-run for 1000 tokens

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/logic/missing-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Sablier V2 (Permit2 inside a proxy plugin) |
| **Finding** | Cantina / Zach Obront, AuditVault 54669 |
| **Vulnerable code** | `permit` then `transferFrom` on a PermitSingle that does not bind the recipient |
| **Harm** | 1000 tokens move from the signer to the front-runner |
| **Chain** | local synthetic |

## TL;DR

The victim signs a Permit2 allowance for the proxy: token, amount 1000, spender = proxy. The signature does not name the recipient or the plugin. Anyone who can make the proxy delegatecall a plugin replays that signature and `transferFrom`s the 1000 to themselves. The same signature fails `permitWitness`, which binds the recipient, and the victim keeps the 1000.

## The vulnerable code

```solidity
function take(address recipient, bytes calldata signature) external {
    Permit2.PermitSingle memory permitSingle = Permit2.PermitSingle({
        token: address(token),
        amount: uint160(AMOUNT),
        expiration: type(uint48).max,
        nonce: 0,
        spender: address(this)
    });
    // @> VULN: the signature names the proxy, the token, and the amount, not the recipient.
    permit2.permit(victim, permitSingle, DEADLINE, signature);
    permit2.transferFrom(victim, recipient, uint160(AMOUNT), address(token));
}
```

`address(this)` is the proxy because `take` runs by delegatecall. The signed spender matches. `recipient` is chosen by the caller and is not in the hash.

## Root cause

`PermitSingle` commits the token, the amount, the nonce, the deadline, and the spender. It does not commit the action the allowance will be used for. A plugin that calls `permit` and then `transferFrom` can send the tokens anywhere. The recommended fix is `permitWitnessTransferFrom`, with the recipient (and the call) inside the signed witness.

## Preconditions

The victim holds 1000 tokens and has approved Permit2. They signed the PermitSingle for spender = proxy, nonce 0, amount 1000. The signature is known to the front-runner. The front-runner can make the proxy execute the plugin. No other privilege is required. The signature was precomputed for chain id 1 and this Permit2 address.

## Attack walkthrough

1. The victim's balance is set to 1000 and Permit2's allowance is the standing max approval.
2. The proxy delegatecalls the plugin with the signature and the front-runner as recipient.
3. `permit` hashes the PermitSingle without the recipient. `ecrecover` returns the victim, so the allowance is opened.
4. `transferFrom` sends 1000 from the victim to the front-runner. The victim ends at 0.

The control calls `permitWitness` with the same signature and the front-runner as recipient. The witness hash includes the recipient, the signer does not recover, and the 1000 stays with the victim.

## Diagrams

```mermaid
flowchart TD
    A["Victim signs PermitSingle for the proxy and 1000 tokens"] --> B["Front-runner delegatecalls the plugin with that signature"]
    B --> C["VULN: the hash does not include the recipient"]
    C --> D["ecrecover returns the victim"]
    D --> E["transferFrom sends 1000 to the front-runner"]
    E --> F["Witness hash binds the recipient and the same signature reverts"]
```

## Impact

The front-runner receives 1000 tokens. The victim's balance goes from 1000 to 0. Binding the recipient in the signature stops the pull and the victim keeps the 1000.

## Remediation

Use `permitWitnessTransferFrom` and require the proxy to check that the witness contains the target and the recipient before forwarding the call. Do not accept a bare `permit` signature inside a plugin.

## Fix

**Bind the recipient in the Permit2 witness.** `take` now calls `_permitWitnessTransfer`, which calls `permitWitness` with the recipient, so the signature has to cover that address. No state variable is added or reordered, and `take(address,bytes)` is unchanged. `takeBound` is left as it was.

```diff
     function take(address recipient, bytes calldata signature) external {
+        // The signature must bind the recipient. A PermitSingle that omits it does not recover the victim.
+        _permitWitnessTransfer(recipient, signature);
+    }
+
+    function _permitWitnessTransfer(address recipient, bytes calldata signature) internal {
         Permit2.PermitSingle memory permitSingle = Permit2.PermitSingle({
             token: address(token),
             amount: uint160(AMOUNT),
             expiration: type(uint48).max,
             nonce: 0,
             spender: address(this)
         });
-        // @> VULN: the signature names the proxy, the token, and the amount, not the recipient.
-        permit2.permit(victim, permitSingle, DEADLINE, signature);
+        permit2.permitWitness(victim, permitSingle, DEADLINE, recipient, signature);
         permit2.transferFrom(victim, recipient, uint160(AMOUNT), address(token));
     }
```

**Why it stops the exploit.** The attack signature is a PermitSingle over the proxy, the token, and 1000. `permitWitness` hashes the front-runner as the recipient. `ecrecover` does not return the victim, so Permit2 reverts `WitnessMismatch` before `transferFrom`. The patched playground run reverts with profit 0. In Foundry the victim is funded with 1000 before `run()`; after the revert they still hold 1000 and the caller holds 0. A witness signature that names `0x0000000000000000000000000000000000000B0B` pays that address 1000. The same signature used for the caller reverts, and the signer keeps the 1000.

**Provenance.** Cantina finding 3.2.3 (Zach Obront, July 2023) recommends `permitWitnessTransferFrom`, with the witness covering at least the target and the function, and ideally the parameters ([report](https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf)). Sablier acknowledged the finding and said they would document the danger of Permit2 signatures in plugins. Cantina marked it Acknowledged. `v2-periphery` did not add `executeWithPermit2` or a witness permit. This model's `permitWitness` binds the recipient, which is the parameter the caller chooses, and `take` now uses that check.

**Verified with Foundry.** The patched copy is [patch/src/test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning.sol](patch/src/test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning.sol). [test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning_patch.sol](test/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning_patch.sol) runs the same `Exploit` against it. The original test file is the control.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_frontrun_permit_pulls_1000` (control, original code) | PASS: caller receives 1000, victim ends at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `WitnessMismatch`; the pre-funded victim keeps 1000; caller balance stays 0 |
| `test_patched_signedRecipientIsPaid` (witness signature) | PASS: signature for `0x0000000000000000000000000000000000000B0B` pays that address 1000; the same signature for the caller reverts and the signer keeps 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed plugin. "Go to the fix" stops on `_permitWitnessTransfer(recipient, signature)` in `take`. The replay reverts with `WitnessMismatch` and profit 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/54669-any-plugins-using-permit2-can-steal-funds-with-frontrunning.md
- Cantina report (Sablier, July 2023, Zach Obront): https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf
- Blamed pattern: `SablierV2ProxyTarget` Permit2 `permit` + `transferFrom` (finding quotes `SablierV2ProxyTarget.sol` around the permit2 transfer). Permit2 typed data follows Uniswap's `PermitSingle`: https://github.com/Uniswap/permit2
