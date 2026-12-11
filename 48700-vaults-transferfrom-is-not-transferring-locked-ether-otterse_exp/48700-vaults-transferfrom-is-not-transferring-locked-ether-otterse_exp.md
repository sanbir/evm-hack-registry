# Abacus: transferFrom leaves ethLocked with the seller

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Seller ends with 2 WETH after posting 1. Buyer holds 100 tickets, 0 ethLocked, and adjust reverts |
| **Vulnerable contract** | `Vault.transferFrom` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · undated public note, copyright 2022 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`transferFrom` moves the tickets and then subtracts `totalTransferRequested * 0.001 ether / 100` from the sender's `ethLocked`. Nothing ever writes `totalTransferRequested` from the tickets being moved, so the product is 0. The seller keeps 1 WETH of locked credit after the tickets are gone, withdraws it, and also keeps the 1 WETH the buyer paid. The buyer's `ethLocked` stays 0, so `adjust` underflows. The seller's balance goes from 1 WETH to 2 WETH.

## The vulnerable code

```solidity
trader[from].tickets = 0;
trader[to].tickets += moved;
uint256 lockedMoved = totalTransferRequested * 0.001 ether / 100; // @> VULN: totalTransferRequested was never computed, so this is 0
trader[from].ethLocked -= lockedMoved;
_createNewPosition(to, totalTransferRequested * 0.001 ether / 1e18, lockedMoved);
```

The OtterSec note says to compute `totalTransferRequested` from the positions being transferred. The fixed branch in this reduction moves `trader[from].ethLocked` with the tickets.

## Root cause

`totalTransferRequested` is a storage word that the transfer never assigns. Both of the quoted scalings, `* 0.001 ether / 100` and `* 0.001 ether / 1e18`, therefore evaluate to 0. The sender's `ethLocked` is unchanged. The recipient's new position is created with 0 locked ETH. `withdraw` still pays whatever `ethLocked` says, and `adjust` subtracts from the recipient's empty balance.

## Preconditions

- The seller buys a position: 1 WETH in, 100 tickets, `ethLocked` of 1 WETH.
- The buyer pays the seller 1 WETH for those tickets.
- `transferPosition` moves every ticket and uses the unfixed formula.

## Attack walkthrough

1. The seller purchases. The vault holds 1 WETH and credits the seller.
2. The buyer transfers 1 WETH to the seller.
3. The tickets move to the buyer. `ethLocked` on the seller stays 1 WETH. The buyer's lock stays 0.
4. The seller withdraws and receives that 1 WETH back.
5. The seller's balance is 2 WETH. The vault is empty.
6. The buyer's `adjust(1)` underflows.
7. The control moves the 1 WETH lock to the buyer. The seller's withdraw pays 0, so the seller keeps only the sale price, and the vault still holds the collateral.

## Diagrams

```mermaid
flowchart TD
    A["Seller buys 100 tickets for 1 WETH"] --> B["Buyer pays 1 WETH for the tickets"]
    B --> C["VULN: locked delta is totalTransferRequested times 0"]
    C --> D["Seller ethLocked stays 1 WETH"]
    D --> E["Seller withdraws the 1 WETH"]
    E --> F["Seller holds 2 WETH and buyer adjust reverts"]
    C --> G["Control moves ethLocked with the tickets"]
    G --> H["Seller keeps only the 1 WETH price"]
```

## Impact

The buyer paid 1 WETH and received tickets that cannot be adjusted, because `ethLocked` is 0. The seller recovered the original collateral on top of the sale price, a gain of 1 WETH against the starting balance. The vault that should still custody that collateral is empty.

## Fix

**Move the sender's locked ETH to the recipient together with the tickets.** In the unfixed
branch, `transferPosition` now takes the moved amount from the sender's `ethLocked` instead of
the never-assigned `totalTransferRequested`, and `_createNewPosition` credits that same amount to
the recipient instead of the second zero-valued product. Nothing else changes: the storage layout,
the interface, `purchase`, `withdraw` and `adjust` are as before.

```diff
         } else {
-            lockedMoved = totalTransferRequested * 0.001 ether / 100; // @> VULN: totalTransferRequested was never computed, so this is 0
+            lockedMoved = trader[from].ethLocked; // FIX: the whole position moves, so its locked ETH moves with the tickets
         }
         trader[from].ethLocked -= lockedMoved;
         _createNewPosition(to, totalTransferRequested * 0.001 ether / 1e18, lockedMoved);
     }
 
     function _createNewPosition(address to, uint256 reported, uint256 lockedMoved) internal {
         if (fixedMode) {
             trader[to].ethLocked += lockedMoved;
         } else {
-            trader[to].ethLocked += reported;
+            trader[to].ethLocked += lockedMoved; // FIX: the recipient is credited the locked ETH it now backs
         }
```

**Why it stops the exploit.** The harm needs the seller to keep 1 WETH of `ethLocked` after the
100 tickets have gone to the buyer. With the fix the transfer moves that 1 WETH lock: the seller's
`ethLocked` drops to 0 and the buyer's becomes 1 WETH. The run's own check that the buyer's lock
is still 0 then reverts with `buyer ethLocked`, before the withdraw, and the whole run is rolled
back: the seller ends with its own 1 WETH, not 2. Run without that check, the seller's withdraw
pays 0, the 1 WETH collateral stays in the vault, and the buyer's `adjust(1)` succeeds.

**Provenance.** OtterSec's Abacus report (Patch note under this finding) says Abacus changed
`transferFrom` to transfer the entire trader profile to the new user, in commit `56e1ef8`. That
commit is not public (the Abacus-wtf GitHub organisation has no contracts repository), so the patch
applies the described fix to this reduction: the transfer moves all of the sender's tickets, so the
whole profile is the tickets plus all of `ethLocked`. OtterSec's remediation, computing
`totalTransferRequested` from the transferred positions, needs per-ticket amounts the reduction
does not model; for a full transfer it gives the same result.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse.sol](patch/src/test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse.sol);
[test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse_patch.sol](test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse_patch.sol)
runs the same `Exploit` against it.

```bash
cd 48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_seller_withdraws_locked_eth_after_transfer` (control, original code) | PASS: seller goes from 1 WETH to 2, buyer holds 100 tickets with 0 locked, `adjust` reverts, vault holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buyer ethLocked`; seller keeps 1 WETH, buyer keeps 1 WETH, no position booked |
| `test_patched_lockedEthFollowsTheTickets` (functionality) | PASS: seller lock 0, buyer lock 1 WETH; seller's withdraw leaves it at the 1 WETH price, vault keeps 1 WETH; buyer's `adjust(1)` works |
| `test_patched_purchaseAndWithdrawStillWork` (functionality) | PASS: purchase books 100 tickets and 1 WETH locked; withdraw returns the 1 WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the line that now moves the seller's
whole `ethLocked` with the tickets.

## How to reproduce

```bash
cd 48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse_exp
forge test -vv
```

`test_exploit_seller_withdraws_locked_eth_after_transfer` asserts the seller's balance rose from 1 WETH to 2, the buyer has 100 tickets and 0 locked, and `adjust` reverted. `test_control_locked_eth_follows_the_tickets` asserts the buyer receives the 1 WETH lock and the seller keeps only the price.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse.md
- OtterSec Abacus note: https://abacus.wtf/
- The public note is copyright 2022 and does not name a month, so the date marker is 1970-01 rather than an invented month.
