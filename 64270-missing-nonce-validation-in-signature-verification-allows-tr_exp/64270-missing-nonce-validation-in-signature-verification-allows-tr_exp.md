# Securitize OnRamp replay — signed transactions remain valid after use

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64270-missing-nonce-validation-in-signature-verification-allows-tr.md -->
<!-- date: 2025-07 -->

> **Vulnerability classes:** vuln/bridge/replay · vuln/auth/signature-validation · vuln/logic/missing-validation

> **Reproduction:** Local synthetic, runnable offline with `forge test -vvv` in [the PoC folder](.). The browser replay calls `Exploit.run()` and verifies duplicate DS issuance.

## Key info

| Field | Value |
|---|---|
| Loss | 200 synthetic DS tokens issued after replaying one 100-USDC authorization |
| Vulnerable contract | `SecuritizeOnRamp` |
| Attacker | Any party able to resubmit a previously valid pre-approved transaction |
| Chain | Local EVM synthetic (audit finding; no historical fork) |
| Compiler | Solidity 0.8.24 |
| Bug class | Missing nonce validation / signature replay |

## TL;DR

`executePreApprovedTransaction` includes a nonce in the signed payload, but only increments the stored nonce. It never requires the supplied nonce to equal the current expected nonce. A once-valid nonce-zero subscription can therefore be submitted twice, executing the destination call twice and issuing duplicate investor tokens.

## The vulnerable code

The reduction preserves the material line from `SecuritizeOnRamp.sol`:

```solidity
// FIX: require(txData.nonce == noncePerInvestor[txData.senderInvestor], "invalid nonce");
noncePerInvestor[txData.senderInvestor] = noncePerInvestor[txData.senderInvestor] + 1; // @> VULN: stored nonce is incremented but txData.nonce is never validated, so an old valid signature replays.
(bool ok,) = txData.destination.call(txData.data);
```

## Root cause

Authenticity and freshness are separate properties. Signature recovery proves an authorization was produced by a permitted signer; it does not prove that the authorization has not already been consumed. Incrementing `noncePerInvestor` after recovery does not invalidate an old payload unless `txData.nonce` is compared to that stored value first.

## Preconditions

- A valid signed subscription payload exists.
- The investor still has the assets/allowance required by the destination on replay.
- The attacker can submit the valid payload again.

## Attack walkthrough

1. `Exploit.run()` funds its synthetic investor with 200 USDC and prepares one nonce-zero subscription.
2. The first call transfers 100 USDC and issues 100 DS tokens.
3. The on-ramp increments its stored nonce but accepts no equality check.
4. The exact same signature and `txData` execute again.
5. The invariant assertions show stored nonce `2`, 200 DS issued, and all 200 USDC consumed.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant R as SecuritizeOnRamp
    participant D as Subscription destination
    A->>R: valid signature and nonce 0
    R->>D: execute subscription
    D-->>A: issue 100 DS
    A->>R: replay same signature and nonce 0
    R->>D: executes again because nonce is unchecked
    D-->>A: issue another 100 DS
```

## Impact

Every previously valid authorization can be replayed until the investor's available balance or allowance is exhausted. That can duplicate subscriptions, swaps, token issuance, and accounting effects.

## Remediation

Before signature recovery and the destination call, require `txData.nonce == noncePerInvestor[txData.senderInvestor]`; then increment it exactly once. Reject mismatched or stale nonces.

## Fix

**Accept a pre-approved transaction only at the investor's current nonce.** `executePreApprovedTransaction`
now requires `txData.nonce == noncePerInvestor[txData.senderInvestor]` before it consumes the
nonce and calls the destination, reverting with `InvalidEIP712SignatureError` otherwise. The
require takes the place of the PoC's `// FIX:` comment line; storage layout, interface and line
numbers are unchanged.

```diff
         bytes32 digest = hashTx(txData);
         require(signature.length != 0 && digest != bytes32(0), "InvalidEIP712SignatureError");
-        // FIX: require(txData.nonce == noncePerInvestor[txData.senderInvestor], "invalid nonce");
-        noncePerInvestor[txData.senderInvestor] = noncePerInvestor[txData.senderInvestor] + 1; // @> VULN: stored nonce is incremented but txData.nonce is never validated, so an old valid signature replays.
+        require(txData.nonce == noncePerInvestor[txData.senderInvestor], "InvalidEIP712SignatureError"); // FIX: the signed nonce must be the investor's current nonce
+        noncePerInvestor[txData.senderInvestor] = noncePerInvestor[txData.senderInvestor] + 1; // consumes the nonce just checked on the line above, so the same txData cannot run twice
         (bool ok,) = txData.destination.call(txData.data);
         require(ok, "destination call failed");
```

**Why it stops the exploit.** The first submission of the nonce-0 subscription matches the stored
nonce 0 and runs; it moves the stored nonce to 1. The replay carries the same nonce 0, so the new
check fails and the call reverts with `InvalidEIP712SignatureError` before the destination is called
a second time. The revert unwinds the whole `Exploit.run()`: 0 DS issued instead of 200, the
stored nonce stays 0 and no USDC reaches the destination. Fresh transactions with the next nonce
still execute.

**Provenance.** Cyfrin's recommendation (finding 7.1.1 in the
[report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-23-cyfrin-securitize-onofframp-bridge-v2.1.md))
is this explicit check with `InvalidEIP712SignatureError`. Securitize shipped a different change in
[commit 65179bc](https://github.com/securitize-io/bc-on-off-ramp-sc/commit/65179bcf41ed859106069dcaa751f5a2cec3038e):
`hashTx` hashes `noncePerInvestor[txData.senderInvestor]` instead of `txData.nonce`, so a signature
over a used nonce recovers a non-signer and the call reverts with the same error. Both accept a
signature only for the investor's current nonce. This reduction stands in a placeholder byte for the
ECDSA recovery, which does not bind the digest, so the shipped change would have no effect here;
the patch enforces the same condition explicitly, as Cyfrin recommended.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64270-missing-nonce-validation-in-signature-verification-allows-tr.sol](patch/src/test/64270-missing-nonce-validation-in-signature-verification-allows-tr.sol);
[test/64270-missing-nonce-validation-in-signature-verification-allows-tr_patch.sol](test/64270-missing-nonce-validation-in-signature-verification-allows-tr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_replaysOneSignedSubscription` (control, original code) | PASS: one nonce-0 authorization runs twice, 200 DS issued, stored nonce 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidEIP712SignatureError`; 0 DS issued, nonce 0, destination holds 0 USDC |
| `test_patched_replayRejectedAfterOneExecution` (replay alone) | PASS: first execution issues 100 DS; the replay reverts, leaving 100 DS, nonce 1 and 100 USDC unspent |
| `test_patched_sequentialNoncesStillWork` (functionality) | PASS: nonces 0, 1, 2 execute (300 DS); nonce 3 submitted early reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed on-ramp. "Go to the fix" stops on the nonce check that rejects the
replayed nonce 0.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/64270-missing-nonce-validation-in-signature-verification-allows-tr_exp
forge test -vvv
```

The browser bundle is generated from [`scripts/poc-configs/64270-missing-nonce-validation-in-signature-verification-allows-tr.mjs`](../../../../drafts/crypto-training/crypto-training/scripts/poc-configs/64270-missing-nonce-validation-in-signature-verification-allows-tr.mjs).

## Sources

- [AuditVault finding #64270](https://github.com/Auditware/AuditVault/blob/main/findings/64270-missing-nonce-validation-in-signature-verification-allows-tr.md)
- [Cyfrin Securitize On/Off Ramp report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-23-cyfrin-securitize-onofframp-bridge-v2.1.md)
- [Securitize remediation commit `65179b`](https://github.com/securitize-io/bc-on-off-ramp-sc/commit/65179bcf41ed859106069dcaa751f5a2cec3038e)