# Taiko: any caller can signal a 100 withdrawal from the bridge

> **Vulnerability classes:** vuln/bridge/message-spoofing · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Taiko |
| **Finding** | Sigma Prime Taiko, AuditVault 35996 |
| **Vulnerable code** | `Bridge.processMessage` |
| **Harm** | Any caller stores a signal as the bridge and withdraws 100. The control rejects SignalService as `message.to` and credits 0 |
| **Chain** | local synthetic |

## TL;DR

`sendMessage` and `processMessage` have no relayer role. `processMessage` calls `message.to` with `message.data`. The caller points that at `SignalService.sendSignal` and passes the hash of a message that pays 100 to themselves. `sendSignal` records the hash under `msg.sender`, which is the bridge. The next `processMessage` of that withdrawal sees the signal and transfers 100. The control refuses `message.to == signalService`, so the hash is never stored and nothing is credited.

## The vulnerable code

```solidity
function processMessage(Message calldata m) external {
    if (m.to == address(signal)) {
        // @> VULN: any caller can make the bridge call SignalService
        invoked = m.to;
        (bool ok,) = m.to.call(m.data);
        require(ok, "call");
        return;
    }
    bytes32 h = keccak256(abi.encode(m.owner, m.to, m.value));
    require(signal.signaled(address(this), h), "signal");
    require(token.transfer(m.owner, m.value), "pay");
    released = m.value;
}
```

`sendSignal` is `signaled[msg.sender][signal] = true`. After the bridge calls it, `signaled[bridge][hash]` is true.

## Root cause

The bridge will call any address. A call into the signal service is indistinguishable from the bridge signaling a message itself, because the signal is keyed by `msg.sender`.

## Preconditions

The bridge holds 100. The caller is any account. There is no relayer allow-list on `sendMessage` or `processMessage`. Both steps are in one transaction. No second chain and no timestamp change are required: the signal service and the bridge are the two contracts the message passes through.

## Attack walkthrough

1. Mint 100 to the bridge. See [output.txt](output.txt).
2. Hash a message whose owner is the caller and whose value is 100.
3. `processMessage` a message whose `to` is the signal service and whose data is `sendSignal(hash)`.
4. The signal is stored under the bridge.
5. `processMessage` the withdrawal. The bridge transfers 100 to the caller.
6. The control's `processStrict` reverts when `to` is the signal service. The hash is not stored. The caller's balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Caller hashes a 100 withdrawal"] --> B["processMessage targets SignalService"]
    B --> C["Bridge calls sendSignal"]
    C --> D["Hash is stored under the bridge"]
    D --> E["processMessage of the withdrawal"]
    E --> F["Signal check passes"]
    F --> G["Bridge pays the caller 100"]
```

## Impact

The bridge's 100 is transferred to the caller. No trusted relayer is involved. Blocking `message.to` from being the signal service stops the signal from being stored, and the withdrawal does not pay.

## Remediation

Reject `message.to` values that are not the vault's message handler, and do not allow the bridge to call `SignalService.sendSignal`.

## Fix

**Never let the bridge invoke the signal service.** `processMessage` treats a message whose
`to` is SignalService as a special address: the message is consumed and `message.to` is not
called. This is the check Taiko added for this bug in
[PR 15385](https://github.com/taikoxyz/taiko-mono/pull/15385). Nothing else changes: the
storage layout, the external interface and the withdrawal path are as before.

```diff
     function processMessage(Message calldata m) external {
         if (m.to == address(signal)) {
-            // @> VULN: any caller can make the bridge call SignalService
-            invoked = m.to;
-            (bool ok,) = m.to.call(m.data);
-            require(ok, "call");
+            // FIX: SignalService is a special address the bridge never invokes (Taiko PR 15385).
+            // The message is consumed without calling message.to, so the bridge can never
+            // become msg.sender of sendSignal and store a hash the caller chose.
+            // (invoked stays unset: nothing was called.)
             return;
         }
```

**Why it stops the exploit.** The attack needs the bridge to be `msg.sender` of
`SignalService.sendSignal(hash)`, so that `signaled[bridge][hash]` becomes true for a withdrawal
the caller made up. With the fix the spoof message never reaches SignalService. The forged
withdrawal then fails the signal check with `signal`, `run()` reverts, and the bridge keeps its
100. The caller receives 0.

**Provenance.** Sigma Prime recommended restricting `message.to` to the contracts the bridge may
call, and restricting the invoked selector. Taiko fixed it in
[PR 15385](https://github.com/taikoxyz/taiko-mono/pull/15385) ("handle message.to ==
signal_service", merged 2023-12-15): `processMessage` treats `message.to` equal to the signal
service, like address 0 and the bridge itself, as a special address. The message is marked done
and the target is not invoked. The patch adopts that check. Sigma Prime's report, and the
Sources section below, cite [PR 15577](https://github.com/taikoxyz/taiko-mono/pull/15577) as the
resolution. That later PR (merged 2024-01-26) only added an owner-managed `addressBanned` list on
top of the 15385 check; the signal-service check was already in place. The ban list is left out
here. This model has no message status and no value refund, so the special branch only returns.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.sol](patch/src/test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.sol);
[test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim_patch.sol](test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_any_caller_credits_100` (control, original code) | PASS: the caller gets 100, `released` 100, the bridge is empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `signal`; replayed outside `run()`, SignalService is not invoked, no hash is stored, the bridge keeps 100 and the attacker has 0 |
| `test_patched_signaledWithdrawalStillPays` | PASS: a withdrawal the bridge really signaled pays 40 to its owner. Unsignaled messages and other amounts still revert with `signal` |
| `test_patched_signalServiceTargetIsInert` | PASS: any caller's message to SignalService stores no signal and invokes nothing. `processStrict` still rejects it with `banned` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops in `processMessage`, where the
message to SignalService returns without calling it.

## How to reproduce

```bash
cd 35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.md
- Report: https://github.com/sigp/public-audits/blob/master/reports/taiko/review.pdf
- Fix: Taiko PR 15577, additional checks on `message.to`
- Synthetic: [test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.sol](test/35996-fraudulent-messages-may-be-sent-through-the-bridge-sigmaprim.sol)
