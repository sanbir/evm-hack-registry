# Sweep n Flip — LayerZeroAdapter.executeMessages irrecoverable state

> **Vulnerability classes:** vuln/dos/frozen-funds · locked-funds · cross-chain-message · bridge-message-validation

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt). PoC:
> [test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable_exp.sol](test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — pending cross-chain NFT delivery permanently lost |
| **Protocol** | Sweep n Flip Bridge / LayerZeroAdapter |
| **Vulnerable code** | `LayerZeroAdapter.executeMessages` — executes index 0, pops last |
| **Bug class** | Array pop mismatch → wrong message deleted, correct one stuck/re-run |
| **Finding** | Cantina — Sweep n Flip Bridge, Nov 2024 · #46494 · reporter **slowfi** |
| **Report** | [cantina_sweepnflip_bridge_november2024.pdf](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.md) |
| **Status** | Audit finding — PRs 9/13; residual issues noted by Cantina |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Failed LZ deliveries are stored in `s_pendingMessagesToExecute`.
2. `executeMessages` runs `pending[0]` but `pop()` removes the **last** element.
3. With `[msg1, msg2]`: first call delivers token 1 and **deletes msg2**.
4. Second call re-runs msg1 (already delivered) and clears the queue — **token 2 is gone forever**.

---

## The vulnerable code

```solidity
bytes memory payload = s_pendingMessagesToExecute[0];
(bool ok,) = address(bridge).call(payload);
// ...
s_pendingMessagesToExecute.pop(); // @> VULN: pops LAST, not the executed index-0 message
```

**Fix:** execute from the last index (swap-and-pop), or assign nonces per message.

---

## Root cause

Mismatch between which message is executed and which is removed from storage.

## Preconditions

- At least two messages queued after failed delivery.
- Operator retries with `limitToExecute_ = 1` (or any partial limit).

## Attack walkthrough

1. Queue failed deliveries for token 1 and token 2.
2. Re-enable deliveries; `executeMessages(1)` → token 1 delivered, msg2 popped.
3. `executeMessages(1)` → re-executes msg1 (reverts ALREADY_DELIVERED), pops msg1.
4. **HARM:** token 2 never delivered, no longer pending — NFT permanently locked.

## Diagrams

```mermaid
sequenceDiagram
    participant Op as Operator
    participant LZ as LayerZeroAdapter
    participant B as Bridge

    Note over LZ: pending = msg1, msg2
    Op->>LZ: executeMessages(1)
    LZ->>B: call pending 0 = msg1
    B-->>LZ: ok token 1 delivered
    Note over LZ: pop last → deletes msg2
    Note over LZ: pending = msg1
    Op->>LZ: executeMessages(1)
    LZ->>B: call pending 0 = msg1 again
    B-->>LZ: revert ALREADY_DELIVERED
    Note over LZ: pop → queue empty, msg2 lost
```

## Impact

Permanent lock of bridged NFTs whose delivery messages are silently dropped from the retry queue.

## Fix

**Execute the last pending message, the one pop() removes.** `executeMessages` reads
`s_pendingMessagesToExecute[s_pendingMessagesToExecute.length - 1]` instead of
`s_pendingMessagesToExecute[0]`, so the message it runs is the message `pop()` deletes. Nothing
else changes: the storage layout, the interface and the rest of the retry loop are as before
(the other edited lines are comments). One behaviour is deliberately left as it was: a retry
whose Bridge call fails still pops its message, as in the original loop. The finding is only about
which index is executed, and this patch does not change the failure handling.

```diff
         for (uint256 i = 0; i < n; i++) {
-            // Execute the FIRST pending message.
-            bytes memory payload = s_pendingMessagesToExecute[0];
+            // FIX: execute the LAST pending message, the one pop() removes below.
+            bytes memory payload = s_pendingMessagesToExecute[s_pendingMessagesToExecute.length - 1];
             (bool ok,) = address(bridge).call(payload);
             if (ok) {
                 // Decode tokenId to clear lock (payload = receiveERC721(to, tokenId)).
                 (, uint256 tokenId) = abi.decode(_skipSelector(payload), (address, uint256));
                 lockedInBridge[tokenId] = false;
             }
 
-            // FIX: execute from the last index (swap-and-pop), or assign nonces per msg.
-            // With [msg1, msg2]: executes msg1 but pop removes msg2 — msg2 irrecoverably lost.
-            s_pendingMessagesToExecute.pop(); // @> VULN: pops LAST element, not the executed index-0 message
+            // The executed message and the removed message are now the same element:
+            // with [msg1, msg2] the retry runs msg2 and pops msg2; msg1 stays queued.
+            s_pendingMessagesToExecute.pop(); // removes the message executed above
         }
```

**Why it stops the exploit.** The harm comes from a retry deleting a message it never ran: with
`[msg1, msg2]`, `executeMessages(1)` delivered token 1 and popped token 2's message. With the fix
the first retry delivers token 2 and pops that same message, leaving msg1 queued. The run's check
that the first retry delivered token 1 (`require(bridge.delivered(1), ...)`) reverts with
`token 1 should be delivered` and the run is rolled back. Replaying the same calls on the patched
contracts, the first retry delivers token 2, the second delivers token 1, the queue ends empty
and neither NFT is left locked.

**Provenance.** Cantina's recommendation (finding 3.1.2 in the
[report](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf)): assign
per-message nonces or, as the simple fix, execute the message from the last index, since Solidity
arrays only support `pop()`. Sweep n' Flip replied that the issue was fixed in
`snf-bridge-contracts-v1` PR 9 and PR 13; that repository is not public. The post-fix
`executeMessages` quoted in the same report (finding 3.4.7) reads
`s_pendingMessagesToExecute[lastIndex]`, the last-index approach this patch applies. Cantina noted
that the shipped fixes did not fully mitigate the issue and that they added a new function with
another critical bug; that function is not part of this reduced model. The fix is not the
"swap-and-pop" mentioned in the Key info above: nothing is swapped, the retry simply runs from the
end of the array.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.sol](patch/src/test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.sol);
[test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable_patch.sol](test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: token 1 delivered, token 2 never delivered, still locked, queue empty |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `token 1 should be delivered`; replaying the calls delivers token 2 then token 1 to the user, queue 0, nothing locked |
| `test_patched_retriesDeliverEveryQueuedMessage` (functionality) | PASS: with 3 queued messages, `executeMessages(2)` delivers tokens 3 and 2 and leaves token 1 queued; `executeMessages(10)` delivers it; a further retry is a no-op |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed adapter. "Go to the fix" stops on the line that now reads the last
pending message, the one the loop's `pop()` removes.

## Sources

- [AuditVault finding #46494](https://github.com/Auditware/AuditVault/blob/main/findings/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.md)
- [Cantina report — Sweep n Flip Bridge (Nov 2024)](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf)
- Reduced C2 synthetic from finding-quoted `executeMessages` behavior
