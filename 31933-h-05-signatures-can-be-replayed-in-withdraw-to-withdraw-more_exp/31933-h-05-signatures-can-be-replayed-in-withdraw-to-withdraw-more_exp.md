# Taiko — withdraw signature replays for another 30 TKO

> **Vulnerability classes:** vuln/auth/signature-replay · vuln/logic/missing-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Taiko TimelockTokenPool |
| **Finding** | Code4rena 2024-03 Taiko H-05, AuditVault 31933 |
| **Vulnerable code** | `TimelockTokenPool.withdraw(address,bytes)` |
| **Harm** | One signature withdraws 40 TKO, then a second withdraw of 30 TKO |
| **Chain** | local synthetic |

## TL;DR

`withdraw(address,bytes)` hashes only `"Withdraw unlocked Taiko token to: "` plus the destination. There is no nonce. The grant recipient signs once. The first call pays the 40 TKO unlocked at that moment. After more of the grant unlocks, the same signature pays another 30 TKO. The control calls withdraw twice with no further unlock and the second payment is 0.

The playground keeps one `block.timestamp`. `passTime` moves `unlockStart` backward by 30 seconds, which is the same `_calcAmount` result as mining a block 30 seconds later. The signature bytes were produced offline with `cast wallet sign --no-hash`. There is no `vm.sign` and no warp inside `run()`.

## The vulnerable code

```solidity
bytes32 hash = keccak256(abi.encodePacked("Withdraw unlocked Taiko token to: ", _to));
// @> VULN: no nonce and no amount, so this signature still withdraws after more tokens unlock
address recipient = ECDSA.recover(hash, _sig);
_withdraw(recipient, _to);
```

`_withdraw` pays `amountUnlocked - amountWithdrawn` from the shared vault. A later unlock increases `amountUnlocked`, and the old signature is still valid.

## Root cause

The signed payload does not include a nonce, the grant id, or the amount. Recovery is the only authorization. Anyone who sees the signature can call `withdraw` again whenever the vesting formula unlocks more tokens.

## Preconditions

The signer holds a 100 TKO grant. At the current timestamp, 40 of 100 seconds of the unlock period have elapsed, so 40 TKO is withdrawable. The destination is fixed in the signature. The vault holds the TKO and has approved the pool.

## Attack walkthrough

1. Offline, sign the destination hash. The recovered address is the grant recipient.
2. `withdraw` pays 40 TKO.
3. `passTime(recipient, 30)` makes the unlock formula return 70 TKO. `block.timestamp` does not change.
4. The same signature pays the new remainder, 30 TKO.
5. The destination holds 70 TKO. The second call alone moved 30 TKO.

Without `passTime`, the second call computes `amountToWithdraw = 0`.

## Diagrams

```mermaid
flowchart TD
    A["Recipient signs withdraw to one destination"] --> B["First call pays 40 TKO"]
    B --> C["Unlock cursor moves 30 seconds"]
    C --> D["Same signature is submitted again"]
    D --> E["Second withdraw pays 30 TKO"]
    E --> F["Destination holds 70 TKO"]
```

## Impact

The recipient authorized a withdrawal of the tokens that were unlocked when they signed. The replay pulls 30 TKO more to the same destination. Repeating this for the rest of the vest drains the grant without a new signature.

## Remediation

Include a nonce in the hash and increment it inside `withdraw`. Bind the chain id and the pool address as well.

## Fix

**Bind a per-recipient nonce into the withdraw signature and consume it.** `withdraw` now takes a
`_nonce`, the signed message includes it, and the pool requires it to equal the recipient's
`withdrawalNonces` entry and then increments it. Each signature authorizes exactly one withdrawal.
The new `withdrawalNonces` mapping is appended after `recipients`; the rest of the layout and
`_withdraw` are unchanged. This is the fix Taiko shipped for this finding
([taiko-mono PR #16611](https://github.com/taikoxyz/taiko-mono/pull/16611/files), "fix(protocol):
fix signature reuse bug", merged as `ff2dc11`).

```diff
     mapping(address => Recipient) public recipients;
+    mapping(address => uint256) public withdrawalNonces;
 
-    function withdraw(address _to, bytes memory _sig) external {
+    function withdraw(address _to, uint256 _nonce, bytes memory _sig) external {
         if (_to == address(0)) revert("to");
-        bytes32 hash = keccak256(abi.encodePacked("Withdraw unlocked Taiko token to: ", _to));
-        // @> VULN: no nonce and no amount, so this signature still withdraws after more tokens unlock
+        bytes32 hash = keccak256(abi.encodePacked("Withdraw unlocked Taiko token to: ", _to, _nonce));
+        // FIX: the hash binds the recipient's next withdrawal nonce, which is checked and consumed
         address recipient = ECDSA.recover(hash, _sig);
+        if (withdrawalNonces[recipient] != _nonce) revert("nonce");
+        withdrawalNonces[recipient] += 1;
         _withdraw(recipient, _to);
     }
```

The fix changes the function's selector, so the patched copy of the PoC's `Exploit` reaches the old
`withdraw(address,bytes)` selector through a one-function interface declared at the end of the file.
It still sends the same calldata (same destination and signature bytes):

```diff
-        pool.withdraw(TO, SIG);
+        IWithdrawV1(address(pool)).withdraw(TO, SIG);
```

**Why it stops the exploit.** The attack replays one nonce-less signature: 40 TKO on the first call,
then 30 TKO more after the unlock moves forward. The patched pool has no function for the nonce-less
selector and no fallback, so the first `withdraw(TO, SIG)` reverts with empty data and `run()`
reverts with it. The destination receives 0 TKO and the vault keeps all 100. A signature made for
the new message works once: the functionality test shows the nonce-0 signature paying the 40 TKO,
its replay after 30 more TKO unlock reverting with `nonce`, and a fresh nonce-1 signature paying the
30 TKO.

**Provenance.** The Code4rena report recommended a nonce or other replay protection; Taiko confirmed
the issue and merged PR #16611, which adds the `withdrawalNonces` mapping, the `_nonce` parameter,
the nonce in the signed hash and the check-then-increment. The patch applies that change to this
PoC's reduced pool. One deviation: the PR signs an EIP-712 struct (`Withdrawal(address to,uint256 nonce)`),
because an earlier Taiko change had already moved this hash to EIP-712; the PoC's pool keeps its
plain `abi.encodePacked` message and only adds the nonce. The PR also adds an explicit
zero-address check on the recovered signer, which this pool's `ECDSA.recover` already performs.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more.sol](patch/src/test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more.sol);
[test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more_patch.sol](test/31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: first withdraw pays 40 TKO, the replay pays 30 TKO, destination holds 70 TKO |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts on the first withdraw; destination 0 TKO, vault 100 TKO, nothing recorded as withdrawn |
| `test_patched_signatureWorksOnceThenNeedsNewNonce` (functionality) | PASS: nonce-0 signature pays 40 TKO; its replay after 30 more unlock reverts with `nonce`; a new nonce-1 signature pays 30 TKO (destination 70, vault 30, nonce 2) |
| `test_patched_oldSelectorRemoved` | PASS: a direct call to `withdraw(address,bytes)` fails and moves nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops in the patched pool, on the
`contract TimelockTokenPool {` line where its dispatcher finds no function for the nonce-less
`withdraw(TO, SIG)` and reverts, before the nonce check is reached.

## How to reproduce

```bash
cd 31933-h-05-signatures-can-be-replayed-in-withdraw-to-withdraw-more_exp
forge test -vv
```

## Sources

- AuditVault finding 31933
- https://code4rena.com/reports/2024-03-taiko
- `packages/protocol/contracts/team/TimelockTokenPool.sol` at `f58384f44dbf4c6535264a472322322705133b11`
