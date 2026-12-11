# Chakra: a failed destination message still settles and burns the escrow

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 CHK escrow burned and the message marked settled after a failed destination |
| **Vulnerable contract** | `Handler.receiveCrossChainCallback` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Callback ignores the destination status in mint-burn mode |

## TL;DR

The Code4rena report is about the Cairo handler: `receive_cross_chain_callback` writes `tx_status = SETTLED` and, in mint-burn mode, burns the escrow even when the destination message failed. This playground is that handler in Solidity. A failed status still settles the source message and burns 1000 CHK. The contest's Solidity handler burns only on success.

## The vulnerable code

```solidity
function receive_cross_chain_callback(uint256 id, uint8 crossChainMsgStatus) external returns (bool) {
    Created memory createdTx = created[id];
    if (mode == MODE_MINT_BURN) {
        token.transfer(sink, createdTx.amount);
    }
    created[id] = Created({amount: createdTx.amount, status: SETTLED});
    return true;
}
```

The status argument is unread. A failed destination should leave the escrow in place and must not mark the source message settled.

## Root cause

The callback treats every destination result as success. Mint-burn mode then destroys the tokens that were waiting on the source chain.

## Preconditions

- Mint-burn mode, with 1000 CHK escrowed on the handler.
- The destination reports failure.

## Attack walkthrough

1. The handler holds 1000 CHK for a pending message.
2. The callback arrives with status failed.
3. `txStatus` is written as settled anyway.
4. The 1000 CHK is transferred to the burn sink. The handler balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["1000 CHK sits in escrow"] --> B["Destination callback reports failure"]
    B --> C["Handler ignores the status"]
    C --> D["txStatus is written SETTLED"]
    D --> E["Mint-burn sends the 1000 CHK to the sink"]
```

## Impact

A failed cross-chain message still destroys the source escrow. This run burns 1000 CHK that should have stayed claimable.

## Fix

**Burn and settle only on a successful destination; mark failed messages FAILED.** The callback
now reads `crossChainMsgStatus`. Success burns the escrow in MintBurn mode and writes `SETTLED`;
Failed only writes `FAILED`. The status codes are three new public constants appended at the end
of `Handler`. The storage layout and the existing functions are unchanged.

```diff
     function receive_cross_chain_callback(uint256 id, uint8 crossChainMsgStatus) external returns (bool) {
         Created memory createdTx = created[id];
-        if (mode == MODE_MINT_BURN) {
-            token.transfer(sink, createdTx.amount);
+        if (crossChainMsgStatus == MSG_SUCCESS) { // FIX: burn and settle only when the destination succeeded
+            if (mode == MODE_MINT_BURN) {
+                token.transfer(sink, createdTx.amount);
+            }
+            created[id] = Created({amount: createdTx.amount, status: SETTLED});
         }
-        created[id] = Created({amount: createdTx.amount, status: SETTLED}); // @> VULN: crossChainMsgStatus is ignored, Failed still becomes SETTLED
-        // FIX: if (crossChainMsgStatus != SUCCESS) { created[id].status = FAILED; return true; }
+        if (crossChainMsgStatus == MSG_FAILED) {
+            created[id].status = FAILED; // FIX: a failed destination marks the source tx FAILED; the escrow stays
+        }
         return true;
     }
+
+    // FIX: destination message status codes (1 = Failed, as the callback in the exploit passes) and the FAILED tx status
+    uint8 public constant MSG_FAILED = 1;
+    uint8 public constant MSG_SUCCESS = 2;
+    uint8 public constant FAILED = 3;
 }
```

**Why it stops the exploit.** The harm is the burn of a failed message's escrow. The exploit
delivers the callback with status 1 (Failed). The patched handler skips the Success branch, so no
tokens move to the burn sink, and writes status 3 (`FAILED`) instead of 2 (`SETTLED`). The run's
check that the tx was settled reverts with `not settled` and the run is rolled back: the sink
holds 0 CHK. Repeating the same steps without the exploit's checks leaves the 1000 CHK on the
handler with the tx marked `FAILED`.

**Provenance.** The Code4rena recommendation for H-12
([issue #84](https://github.com/code-423n4/2024-08-chakra-findings/issues/84)): check the given
status and set `tx_status` from it. Chakra confirmed the issue and labelled it as one it intends
to fix; no fix commit is linked. The patch follows the branch structure of the contest's own
Solidity handler (`ChakraSettlementHandler.receive_cross_chain_callback`): burn and `Settled` only
on Success, `Failed` on Failed. The numeric codes are this model's: 1 = Failed is the value the
exploit passes, 2 = Success, and 3 = `FAILED` for the source tx.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t.sol](patch/src/test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t.sol);
[test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t_patch.sol](test/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_failed_message_still_burns` (control, original code) | PASS: status 2 (SETTLED), 1000 CHK in the burn sink, handler holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `not settled`; sink holds 0; the same Failed callback leaves 1000 CHK on the handler and status 3 (FAILED) |
| `test_patched_successCallbackBurnsAndSettles` (functionality) | PASS: a Success callback burns the 1000 CHK escrow and writes SETTLED; a later Failed message keeps its own 250 CHK |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed handler. "Go to the fix" stops on the line that marks the source tx
FAILED instead of burning the escrow.

## How to reproduce

```bash
cd 49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49145-h-12-handlers-receive-cross-chain-callback-will-always-set-t.md
- Code4rena report: https://code4rena.com/reports/2024-08-chakra
