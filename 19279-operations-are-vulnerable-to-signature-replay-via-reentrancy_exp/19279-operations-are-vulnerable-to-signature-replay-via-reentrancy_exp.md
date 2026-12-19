# BLS Wallet — one signature pays twice because the nonce moves too late

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/auth/signature-replay

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy.md -->
<!-- date: 2022-07 -->

## Key info

| | |
|---|---|
| **Protocol** | BLS Wallet |
| **Finding** | Sigma Prime, AuditVault 19279 |
| **Vulnerable code** | `process` increments `nonce` after the value call |
| **Harm** | One signature that authorizes 1 ether pays 2 ether |
| **Chain** | local synthetic (precomputed ECDSA signature) |

## TL;DR

A wallet operation is authorized by a signature over `(nonce, value)`. The nonce is checked, the call sends ether, and only then is the nonce incremented. The recipient is a contract. Its `receive` calls `process` again with the same signature before that increment.

The wallet is funded with 2 ether. The signature authorizes 1 ether at nonce 0. The nested call still sees nonce 0, so it pays another 1 ether. The sink holds 2 ether and the nonce ends at 2.

The control increments the nonce before the call. The nested `process` fails the signature check. The sink holds 1 ether and 1 ether stays in the wallet.

## The vulnerable code

The signature is checked against the current nonce. The payment happens next. The nonce write is last.

```solidity
require(recover(value, nonce, v, r, s) == OWNER, "sig");
(bool ok,) = to.call{value: value}("");
require(ok, "call");
// @> VULN: the nonce is incremented after the call, so a reentering process still sees the signed nonce.
uint256 bumped = nonce + 1;
nonce = bumped;
```

The sink replays once:

```solidity
if (!replayed) {
    replayed = true;
    try gateway.process(to, value, v, r, s) {} catch {}
}
```

## Root cause

The nonce is the replay lock, and it is updated after an untrusted call. A recipient that reenters observes the nonce the signature was made for. The check passes again. Moving the increment above the call invalidates the signature for every nested `process`.

## Preconditions

The signer key is known to this reproduction and the signature was produced offline with `cast wallet sign` over `keccak256(abi.encode(nonce, value))`, then the Ethereum signed-message prefix. The wallet holds 2 ether. The operation sends 1 ether to a contract that reenters exactly once. No aggregator or mempool is required.

## Attack walkthrough

1. The exploit funds the gateway with 2 ether and arms the sink with the precomputed signature for nonce 0 and 1 ether.
2. `ecrecover` of that signature is the owner.
3. `process` checks the signature at nonce 0 and sends 1 ether to the sink.
4. `receive` sets `replayed` and calls `process` again with the same signature.
5. The inner call still sees nonce 0, so it sends another 1 ether.
6. Both calls then increment the nonce. It ends at 2. The sink's balance rose by 2 ether.
7. On the fixed gateway the nonce becomes 1 before the call. The inner signature check fails. The sink receives 1 ether.

## Diagrams

```mermaid
flowchart TD
    A["Owner signature covers nonce 0 and 1 ether"] --> B["process checks the signature and sends 1 ether"]
    B --> C["Sink receive calls process again with the same signature"]
    C --> D["VULN: nonce is still 0 so the second check passes"]
    D --> E["A second 1 ether is sent"]
    E --> F["Nonce is incremented twice and the sink holds 2 ether"]
```

## Impact

A signature that authorizes a 1 ether payment pays 2 ether. The wallet that was funded with 2 ether is left empty. Repeating the reentry would keep paying until the wallet balance is below the operation value.

## Remediation

Increment the nonce after the signature check and before the external call. Nested `process` calls then see the next nonce and the original signature no longer verifies.

## Fix

**Increment the nonce before the value transfer.** `process` now calls `commitNonce()` before sending the ether. That is the only behavior change: the storage layout and the external interface stay the same, and `GatewayFixed` in this file is left as it was. This is the reorder BLS Wallet shipped ([commit e2ee0178](https://github.com/getwax/bls-wallet/commit/e2ee017824504acbe6b9eb2874cc02c6a088641c)).

```diff
     function process(address to, uint256 value, uint8 v, bytes32 r, bytes32 s) external virtual {
         require(recover(value, nonce, v, r, s) == OWNER, "sig");
+        this.commitNonce(); // before the call to prevent reentrancy
         (bool ok,) = to.call{value: value}("");
         require(ok, "call");
-        this.commitNonce();
     }

     function commitNonce() external {
         require(msg.sender == address(this), "only self");
-        // @> VULN: the nonce is incremented after the call, so a reentering process still sees the signed nonce.
+        // Nonce is consumed before the value transfer, so a reentering process sees the next nonce.
         uint256 bumped = nonce + 1;
         nonce = bumped;
         // FIX: increment nonce before the external call.
```

**Why it stops the exploit.** The signature covers nonce 0 and 1 ether. The outer `process` writes nonce 1 before the value transfer, then sends 1 ether. The sink's `receive` calls `process` again with the same signature; `recover` no longer returns the owner, the inner call reverts with `sig`, and the sink's `catch` swallows it. The sink then holds 1 ether and the nonce is 1, so `run()` fails `require(gateway.nonce() == 2, "nonce did not move twice")`. That revert rolls the 2 ether funding back: the sink holds 0 and the gateway holds 0. The same `fund`, `arm`, and `process` calls without that assertion leave the sink with 1 ether, the gateway with 1 ether, and the nonce at 1.

**Provenance.** Sigma Prime's July 2022 review of commit ce7f958 recommended moving `incrementNonce()` to before `_performOperation()`. BLS Wallet shipped that move in commit e2ee0178: `performOperation` calls `incrementNonce()` before `this._performOperation`. This reproduction folds the gateway and the wallet into `Gateway.process`, so the patch moves `this.commitNonce()` the same way. The protocol's `try/catch` around `_performOperation` was already in the contract and is not part of that commit; a failed payment here still reverts the whole transaction, and the nonce bump rolls back with it. The comment on the increment is updated so the patched source no longer describes the late write.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy.sol](patch/src/test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy.sol);
[test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy_patch.sol](test/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19279-operations-are-vulnerable-to-signature-replay-via-reentrancy_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_one_signature_pays_twice` (control, original code) | PASS: the sink holds 2 ether, the gateway holds 0, and the nonce is 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `nonce did not move twice` and both balances roll back to 0; the same calls without that check pay the sink 1 ether, leave 1 ether in the gateway, and leave the nonce at 1 |
| `test_patched_honestPaymentConsumesNonce` (functionality) | PASS: the nonce-0 signature pays 1 ether and the nonce becomes 1; replaying it reverts with `sig`; a signature for nonce 1 pays the second ether (payee 2 ether, nonce 2, gateway 0) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed gateway. "Go to the fix" stops on `commitNonce()`, which now runs before the ether is sent.

## How to reproduce

```bash
cd 19279-operations-are-vulnerable-to-signature-replay-via-reentrancy_exp
forge test -vv
```

`test_one_signature_pays_twice` asserts the sink receives 2 ether. `test_control_nonce_before_call_pays_once` asserts the nested call is rejected and the sink receives 1 ether.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19279-operations-are-vulnerable-to-signature-replay-via-reentrancy.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/bls-wallet/review.pdf
- Review index: https://github.com/sigp/public-audits (BLS Wallet, July 2022, commit ce7f958)
