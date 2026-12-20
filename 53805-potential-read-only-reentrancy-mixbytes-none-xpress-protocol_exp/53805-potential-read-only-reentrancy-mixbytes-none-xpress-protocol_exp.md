# XPress: stale trader balance lends the 1000 reserve

> **Vulnerability classes:** vuln/reentrancy/cross-function · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | XPress |
| **Finding** | MixBytes, AuditVault 53805 |
| **Vulnerable code** | `LOB.withdraw` |
| **Harm** | The trader withdraws 1000 and, while the stored balance is still 1000, the lender sends its 1000 reserve. The trader holds 2000. The fixed order leaves the lender with 1000. |
| **Chain** | local synthetic |

## TL;DR

`withdraw` transfers the token before it decreases `traderBalance`. The callback reads `getTraderBalance` and still sees 1000. The lender sends that amount from its own reserve.

## The vulnerable code

```solidity
        // @> VULN: traderBalance is reduced only after the token transfer returns
        traderBalance[msg.sender] -= amount;
```

## Root cause

The view used by the lender is updated after the external transfer, so a callback observes the pre-debit balance.

## Preconditions

The trader's stored balance and the LOB's cash are both 1000. The lender holds a separate 1000 reserve and trusts `getTraderBalance`.

## Attack walkthrough

1. Credit the trader 1000 and fund the lender with 1000. See [output.txt](output.txt).
2. `withdraw` transfers 1000 before the storage write.
3. The callback reads a balance of 1000.
4. The lender sends 1000.
5. `traderBalance` is then set to 0.
6. The trader holds 2000 and the lender holds 0. The fixed path updates first, so the lender sends nothing.

## Diagrams

```mermaid
flowchart TD
    A["Trader balance is 1000"] --> B["Transfer happens first"]
    B["Transfer happens first"] --> C["Callback still reads 1000"]
    C["Callback still reads 1000"] --> D["Lender sends its reserve"]
    D["Lender sends its reserve"] --> E["Balance is reduced late"]
```

## Impact

The lender loses 1000. The trader receives their own 1000 plus that reserve. Updating the balance before the transfer makes the view return 0.

## Remediation

Decrease `traderBalance` before the token transfer.

## Fix

**Decrease traderBalance before the token transfer.** `withdraw` now subtracts `amount` from
`traderBalance` before `token.transfer`. Storage layout and the external interface are unchanged.
The `updateFirst` control path is left as it was. This is the Checks-Effects-Interactions order
MixBytes recommended and the client recorded as the fix
([MixBytes OnchainCLOB report, H-3](https://github.com/mixbytes/audits_public/blob/master/Hanji/OnchainCLOB/README.md)).

```diff
         }
-        require(token.transfer(msg.sender, amount), "pay");
-        // @> VULN: traderBalance is reduced only after the token transfer returns
+        // FIX: decrease traderBalance before the token transfer (CEI)
         traderBalance[msg.sender] -= amount;
+        require(token.transfer(msg.sender, amount), "pay");
     }
```

**Why it stops the exploit.** The attack needs `getTraderBalance` to still return 1000 during the
token callback. With the debit first, that view returns 0, `Lender.lend` sends nothing, and the
trader holds only the withdrawn 1000. `run()` then fails `require(balance == 2000)` with `got`.
Replaying the same setup against the patched LOB, the callback sees 0, the trader holds 1000, and
the lender keeps its 1000 reserve.

**Provenance.** MixBytes H-3 asked to update the trader's balance before transferring the external
tokens. The client replied that Checks-Effects-Interactions was used; the report marks the finding
Fixed in hanji-contracts commit `70b15ec4`. That repository is private, so this patch applies the
recorded CEI reorder to the PoC's `withdraw`. The same finding is H-3 in the
[XPress OnchainCLOB PDF](https://github.com/mixbytes/audits_public/blob/master/XPress/OnchainCLOB/XPress%20Protocol%20Security%20Audit%20Report.pdf).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol.sol](patch/src/test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol.sol);
[test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol_patch.sol](test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stale_balance_lends_1000_of_the_reserve` (control, original code) | PASS: lender loss 1000e18, attacker holds 2000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `got`; callback sees 0, trader holds 1000e18, lender keeps 1000e18 |
| `test_patched_honestWithdrawStillPays` (functionality) | PASS: honest withdraw pays 1000e18 and clears `traderBalance` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed LOB. "Go to the fix" stops on the `traderBalance` debit that now
runs before the transfer.

## How to reproduce

```bash
cd 53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol_exp
forge test -vv
```
