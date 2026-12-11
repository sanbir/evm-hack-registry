# Boba LP: an unreserved fast withdraw loses 80 when the undo cannot be retried

> **Vulnerability classes:** vuln/logic/share-redemption · vuln/bridge/unreserved-escrow

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri.md -->
<!-- date: 2023-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice's **80** tokens. The LP is paid **180** on a **100** share redemption and the L2 refund never lands |
| **Vulnerable contract** | `L2Pool.withdrawLiquidity` and `Messenger.relay` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Fast-withdraw escrow is not reserved, and a failed `replyNeeded` compensation is consumed |

## TL;DR

Alice calls the L2 fast-withdraw path with 80. The tokens sit in the L2 pool and a message asks L1 to pay her. L1's balance is 0, so it queues `clientPayL2Settlement` instead of paying. The 80 was never reserved. The LP, who holds every share from a 100 deposit, redeems `shares * balance / totalShares` and receives 180. The settlement transfer then reverts, and the messenger has already marked that message used, so it cannot be relayed again. Alice's balance stays 0.

The reserved pool does the same sequence and pays Alice the 80 back. The LP receives only its 100. Stolen is 0, not 80.

## The vulnerable code

```solidity
uint256 amount = shareAmount * bal / totalShares; // @> VULN: redemption uses the full balance, including the unreserved fast-withdraw escrow
```

```solidity
m.used = true;
(bool ok,) = m.to.call(m.data); // @> VULN: a failed compensation is consumed and cannot be relayed again
```

`clientDepositL2` pulls the user's tokens and does not increase a `reserved` counter. `clientPayL1` sends the compensation when L1 cannot pay.

## Root cause

The undo of a fast withdraw needs the same tokens that were just deposited, and it needs a message that can be attempted again if the pool is short. Neither is true. Liquidity withdrawal redeems against the raw balance, and `relay` sets `used` before it knows the call succeeded. A reverting refund does not restore `used`.

## Preconditions

- An LP has deposited the only shares. Adding and removing liquidity is permissionless.
- L1 does not hold enough of the token to pay the fast withdraw. Here it holds 0.
- The compensation is relayed after the LP has withdrawn.

## Attack walkthrough

1. The LP adds 100. `totalShares` is 100 and the pool balance is 100.
2. Alice fast-withdraws 80. The pool balance is 180. A `clientPayL1` message is queued. `reserved` does not exist on this pool.
3. Relaying that message finds L1 short and queues `clientPayL2Settlement(Alice, 80)`.
4. The LP withdraws 100 shares. `100 * 180 / 100 = 180`. The pool balance is 0.
5. Relaying the settlement tries to transfer 80, reverts inside the call, and leaves the message marked used.
6. Alice still has 0. The sink is minted 80.

## Diagrams

```mermaid
flowchart TD
    A["LP deposits 100"] --> B["Alice fast-withdraws 80 into the L2 pool"]
    B --> C["L1 balance is 0, so it queues an L2 refund"]
    C --> D["LP shares redeem the full 180 balance"]
    D --> E["Refund transfer reverts and the message stays used"]
    E --> F["Alice loses 80"]
```

## Impact

The fast-withdraw user loses the amount they deposited. In this run that is 80 tokens, and the LP holds 180. Because the L2 message cannot be relayed again, later liquidity does not replay the failed compensation.

## Fix

**Lock the fast-withdraw escrow until L1 confirms or compensates.** `L2Pool` gets a `reserved`
counter, appended after `totalShares`. `clientDepositL2` adds the deposit to it,
`withdrawLiquidity` redeems shares against `balance - reserved`, and the lock is released either
by the compensation (`clientPayL2Settlement`) or by a new confirmation message,
`clientPayL1Confirmed`, that `L1Pool.clientPayL1` sends after it pays the user. The `Messenger`
and the rest of the interface are unchanged.

```diff
     uint256 public totalShares;
+    uint256 public reserved; // FIX: fast-withdraw escrow locked until L1 confirms or compensates
 
     function clientDepositL2(uint256 amount) external {
         token.transferFrom(msg.sender, address(this), amount);
+        reserved += amount; // FIX: lock the funds the compensation may need
         messenger.send(l1, abi.encodeWithSelector(L1Pool.clientPayL1.selector, msg.sender, amount));
     }
 
     function withdrawLiquidity(uint256 shareAmount) external {
         require(shareAmount <= shares[msg.sender], "shares");
-        uint256 bal = token.balanceOf(address(this));
-        uint256 amount = shareAmount * bal / totalShares; // @> VULN: redemption uses the full balance, including the unreserved fast-withdraw escrow
+        uint256 bal = token.balanceOf(address(this)) - reserved; // FIX: LPs redeem only the unlocked balance
+        uint256 amount = shareAmount * bal / totalShares;
         shares[msg.sender] -= shareAmount;
         totalShares -= shareAmount;
         token.transfer(msg.sender, amount);
     }
 
     function clientPayL2Settlement(address user, uint256 amount) external {
         require(msg.sender == address(messenger), "messenger");
+        reserved -= amount; // FIX: undo releases the lock and refunds the user
         token.transfer(user, amount);
     }
+
+    function clientPayL1Confirmed(uint256 amount) external {
+        require(msg.sender == address(messenger), "messenger");
+        reserved -= amount; // FIX: L1 paid the user, so the escrow becomes pool liquidity
+    }
 }

     function clientPayL1(address user, uint256 amount) external {
         require(msg.sender == address(messenger), "messenger");
         if (token.balanceOf(address(this)) < amount) {
             messenger.send(l2, abi.encodeWithSelector(L2Pool.clientPayL2Settlement.selector, user, amount));
         } else {
             token.transfer(user, amount);
+            messenger.send(l2, abi.encodeWithSelector(L2Pool.clientPayL1Confirmed.selector, amount)); // FIX: confirm so L2 unlocks
         }
     }
```

**Why it stops the exploit.** The harm comes from the LP redeeming Alice's escrow before her
compensation is relayed. With the fix her 80 is locked when she deposits, so the LP's 100 shares
redeem `100 * (180 - 80) / 100 = 100`, and the pool still holds 80 when
`clientPayL2Settlement(Alice, 80)` is relayed. The refund succeeds, Alice ends with 80 and the LP
with its own 100. The run's check that Alice ends with 0 (`require(... == 0, "alice")`) reverts,
the whole run is rolled back, and no LOST-BOBA is marked. The `Messenger` still consumes a message
whose call fails, but the compensation no longer fails.

**Provenance.** Quantstamp's recommendation for this finding: two-phase locking, where L2 locks
the funds the undo needs, L1 sends a confirmation on success or the compensation on failure, and
L2 unlocks or refunds. Boba marked the finding Acknowledged and shipped no code fix: it relied on
UI checks that block bridging when the other side lacks liquidity. The patch implements the
recommendation in the PoC's pools. Quantstamp's other option, a retry queue for failed L2
messages, would leave Alice's refund stuck until new liquidity arrives; the lock removes the cause.
The confirmation message is needed so a successful fast withdraw does not lock the 80 forever.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri.sol](patch/src/test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri.sol);
[test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri_patch.sol](test/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_lp_redeems_unreserved_deposit` (control, original code) | PASS: Alice 0, LP 180, 80 LOST-BOBA marked, compensation message used |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `alice`; replaying the steps, the LP receives 100, Alice is refunded 80, `reserved` returns to 0 |
| `test_patched_fastWithdrawConfirmsAndUnlocks` (functionality) | PASS: L1 pays Alice 80 and confirms; before the confirmation 50 shares redeem 50, after it the remaining 50 shares redeem 130 (LP total 180) |
| `test_patched_liquidityRoundTrip` (functionality) | PASS: add 100, withdraw 40 shares returns 40, nothing locked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pools. "Go to the fix" stops on `withdrawLiquidity`, which now prices
the LP's shares against the 100 that is not locked.

## How to reproduce

```bash
cd 60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri_exp
forge test -vv
```

`test_lp_redeems_unreserved_deposit` calls `run()` and checks the sink holds 80, Alice holds 0, and the LP holds 180. `test_control_reserved_deposit_is_returned` checks the stolen amount is 0, not 80, and Alice receives 80.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/60698-unsafe-replyneeded-messaging-mechanism-quantstamp-boba-1-bri.md
- Quantstamp Boba bridges and LP floating fee: https://certificate.quantstamp.com/full/boba-1-bridges-and-lp-floating-fee/1e5a1e09-bde0-417d-83cd-083234b1409c/index.html
