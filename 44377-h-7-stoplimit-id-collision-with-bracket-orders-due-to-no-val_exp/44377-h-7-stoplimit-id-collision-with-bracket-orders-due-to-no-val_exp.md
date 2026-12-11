# Oku — stop-limit and bracket orders share one id and a cancel pays twice

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/logic/missing-check · vuln/logic/incorrect-state-transition

> **Reproduction:** cheatcode-free local synthetic. `AutomationMaster.generateOrderId` is the audited body. Full trace: [output.txt](output.txt). PoC: [test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_exp.sol](test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val.md -->
<!-- date: 2024-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/stable` · `platform/sherlock` · `has/github` · `severity/high` · `impact/loss-of-funds/direct-drain` · `novelty/variant` · genome: `wrong-condition` · `direct-drain` · `variant` · `frontrun-exposure` · `commitment-uniqueness`

## Key info

| | |
|---|---|
| **Protocol** | Oku custom order types |
| **Finding** | Sherlock 2024-11-oku H-7, AuditVault 44377 |
| **Vulnerable code** | `AutomationMaster.generateOrderId` |
| **Harm** | Attacker deposits 15,000 USDT and receives 20,000. 5,000 USDT is the victim's escrow. Bracket is left owing 5,000 with a 0 balance |
| **Chain** | local synthetic |

## TL;DR

`generateOrderId` is `uint96(keccak256(sender, block.timestamp))`. Bracket and StopLimit both call it. One user, one block, one id. Filling the stop passes that id into `Bracket.fillStopLimitOrder`, which overwrites the live bracket order and pushes the id a second time. `cancelOrder` refunds `amountIn` once per pending copy and never deletes the order, so two cancels pay the overwritten 10,000 USDT twice.

## The vulnerable code

Audited `AutomationMaster.generateOrderId` (`sherlock-audit/2024-11-oku` @ `ee3f781a`):

```solidity
function generateOrderId(address sender) external view override returns (uint96) {
    uint256 hashedValue = uint256(
        // @> VULN: id is keccak(sender, block.timestamp) only — no calling contract, no nonce
        keccak256(abi.encodePacked(sender, block.timestamp))
    );
    return uint96(hashedValue);
}
```

`Bracket._createOrder` then writes that id with no existence check. A stop fill passes `existingOrderId != 0`, skips a fresh id, and hits the same write:

```solidity
if (existingOrderId == 0) {
    existingOrderId = MASTER.generateOrderId(msg.sender);
}
// @> VULN: no check that orders[existingOrderId] is empty
orders[existingOrderId] = Order({orderId: existingOrderId, amountIn: amountIn, recipient: recipient});
pendingOrderIds.push(existingOrderId);
```

`_cancelOrder` removes one array entry and sends `order.amountIn`. The mapping stays. A second copy of the id pays `amountIn` again.

```solidity
// FIX: return uint96(keccak256(abi.encodePacked(sender, block.timestamp, msg.sender, ++nonce)));
// and require(orders[existingOrderId].orderId == 0) before the write.
```

## Root cause

The id has no contract-specific entropy and no nonce, and the bracket book does not reject an id that is already pending. Stop-limit fills are designed to reuse the stop's id. That reuse is safe only if the id cannot already name a bracket order. Same sender plus same `block.timestamp` makes it name one.

## Preconditions

A shared `AutomationMaster`. Bracket and StopLimit both mint ids from it. The caller can open both orders in one block (a contract, or a same-timestamp bundle). Bracket already holds someone else's escrow so the second refund does not run out of tokens.

## Attack walkthrough

1. A victim's bracket order has already escrowed 5,000 USDT. Different sender, different id.
2. The attacker escrows 5,000 USDT with `Bracket.createOrder`. `generateOrderId` returns `keccak(attacker, timestamp)`.
3. In the same block the attacker escrows 10,000 USDT with `StopLimit.createOrder`. The hash inputs have not changed, so the id matches.
4. `performUpkeep` calls `fillStopLimitOrder` with that id. Bracket pulls the 10,000 USDT, overwrites `amountIn` from 5,000 to 10,000, and pushes the id again. Pending copies of the id: 2. Bracket balance: 20,000 USDT (victim 5,000 + attacker 5,000 + stop 10,000).
5. `cancelOrder` twice. Each call transfers the overwritten 10,000 USDT. The attacker receives 20,000 after depositing 15,000.
6. Profit is 5,000 USDT. The victim order is still booked at 5,000 USDT and Bracket's balance is 0.

The control mixes `msg.sender` (Bracket vs StopLimit) and a nonce into the hash. The ids differ, the fill does not overwrite, each cancel returns only that order's deposit, a second cancel of the same id reverts, and the victim withdraws their 5,000 USDT.

## Diagrams

```mermaid
flowchart TD
    A["Victim escrow of 5000 USDT sits in Bracket"] --> B["Attacker creates a 5000 USDT bracket order"]
    B --> C["generateOrderId hashes only sender and timestamp"]
    C --> D["Attacker creates a 10000 USDT stop-limit"]
    D --> E["Same hash, so both orders share one id"]
    E --> F["Stop fill writes that id into Bracket again"]
    F --> G["amountIn overwritten to 10000 and the id is pending twice"]
    G --> H["Two cancels refund 10000 plus 10000"]
    H --> I["Attacker nets 5000 USDT and the victim order is insolvent"]
```

## Impact

Direct loss of other users' escrow. Here the numbers are 15,000 USDT deposited, 20,000 USDT withdrawn, 5,000 USDT stolen, and a 5,000 USDT liability left against a 0 balance. Repeating the pattern against a deeper book drains every other order that shares the contract's token balance.

## Remediation

Put the calling contract and a monotonic nonce into `generateOrderId`, and reject `fillStopLimitOrder` when `orders[existingOrderId]` is already populated. The sponsor fixed the id derivation in [gfx-labs/oku-custom-order-types#1](https://github.com/gfx-labs/oku-custom-order-types/pull/1).

## Fix

**Give every order id its own per-sender nonce.** `AutomationMaster` gains a
`mapping(address => uint96) nonces`, and `generateOrderId` consumes `nonces[sender]++` and
hashes `(sender, nonce, previous blockhash)` instead of `(sender, block.timestamp)`. The function
is no longer `view`. Bracket and StopLimit are unchanged. This is the fix Oku shipped
([commit 9128d1e](https://github.com/gfx-labs/oku-custom-order-types/commit/9128d1e4ad45d6713c455ed9771cc49cdab15347),
"rework order ID generation", listed for issue 761 in
[gfx-labs/oku-custom-order-types#1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)).

```diff
 contract AutomationMaster is IOrderIdMaster {
+    mapping(address => uint96) private nonces; // FIX: per-sender order nonce, shared by Bracket and StopLimit
     ///@notice generate a random and unique order id
-    function generateOrderId(address sender) external view override returns (uint96) {
+    function generateOrderId(address sender) external override returns (uint96) {
+        uint96 nonce = nonces[sender]++; // FIX: every id consumes the sender's next nonce
         uint256 hashedValue = uint256(
-            // @> VULN: id is keccak(sender, block.timestamp) only — no calling contract, no nonce — so Bracket and StopLimit collide
-            keccak256(abi.encodePacked(sender, block.timestamp))
+            keccak256(abi.encodePacked(sender, nonce, blockhash(block.number == 0 ? 0 : block.number - 1))) // FIX: nonce + previous blockhash
         );
         return uint96(hashedValue);
-        // FIX: keccak(sender, block.timestamp, msg.sender, ++nonce) so each contract and each order is distinct
     }
 }
```

**Why it stops the exploit.** The attack needs the attacker's bracket order and stop-limit,
opened in the same block, to share one id. With the fix the bracket order takes nonce 0 and the
stop-limit nonce 1, so the two hashes differ. The stop fill would open its own bracket order
instead of overwriting the 5,000 USDT one and pushing its id a second time, and a repeated cancel
of one id reverts with `Order not active`. In the PoC's run the check that the ids collided
(`require(stopOrderId == bracketOrderId)`) reverts with `ids diverged` and the whole run is rolled
back: the attacker keeps its own 15,000 USDT and no more, and Bracket still holds and books the
victim's 5,000 USDT.

**Provenance.** Oku's shipped change, applied to the PoC's `AutomationMaster`. One deviation:
the EVM Playground replays the PoC at block 0, where the shipped `block.number - 1` underflows,
so the patch reads `blockhash(block.number == 0 ? 0 : block.number - 1)`; on every block from 1
on it is the shipped expression. The watson's recommendation (pass the calling contract and a
global nonce) was not what Oku merged, and the existence check on `orders[existingOrderId]`
suggested in Remediation above was not shipped either: the merged `Bracket._createOrder` still
writes the order unchecked. The per-sender nonce alone already removes the collision.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val.sol](patch/src/test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val.sol);
[test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_patch.sol](test/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_double_cancel_steals_victim_escrow` (control, original code) | PASS: ids collide, attacker deposits 15,000 and gets 20,000 USDT, Bracket left at 0 while the victim order books 5,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ids diverged`; attacker holds 15,000 USDT, profit 0; Bracket keeps 5,000 USDT and the victim withdraws it |
| `test_patched_bracketAndStopFillGetDistinctIds` (functionality) | PASS: same-block bracket and stop ids differ, the fill opens a third order, cancels refund 5,000 and 10,000, a repeated cancel reverts, the victim gets 5,000 back |
| `test_patched_sameBlockIdsAreUnique` (functionality) | PASS: three ids for one sender in one block are all different |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `AutomationMaster`. "Go to the fix" stops on the hash that gives the
stop-limit a different id from the attacker's bracket order.

## How to reproduce

```bash
cd 44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44377-h-7-stoplimit-id-collision-with-bracket-orders-due-to-no-val.md
- Sherlock judging: https://github.com/sherlock-audit/2024-11-oku-judging
- Finding source link: https://github.com/sherlock-audit/2024-11-oku-judging/issues/761
- Audited code: https://github.com/sherlock-audit/2024-11-oku/blob/ee3f781a73d65e33fb452c9a44eb1337c5cfdbd6/oku-custom-order-types/contracts/automatedTrigger/AutomationMaster.sol
- Bracket fill and cancel: https://github.com/sherlock-audit/2024-11-oku/blob/ee3f781a73d65e33fb452c9a44eb1337c5cfdbd6/oku-custom-order-types/contracts/automatedTrigger/Bracket.sol
- StopLimit handoff: https://github.com/sherlock-audit/2024-11-oku/blob/ee3f781a73d65e33fb452c9a44eb1337c5cfdbd6/oku-custom-order-types/contracts/automatedTrigger/StopLimit.sol
