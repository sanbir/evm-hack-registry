# Regnum DEToken pays interest on tokens that were just transferred

> **Vulnerability classes:** vuln/arithmetic/interest-on-transfer · vuln/defi/interest-mint

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob is credited 440 of interest. Interest on the 100 he already held is 40. The extra mint is 400 |
| **Vulnerable contract** | `DEToken.transfer` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Interest uses the recipient balance after the incoming transfer and the recipient's old index |

```mermaid
flowchart TD
    A["Pool index is 1.5. Bob holds 100 at index 1.1. Alice holds 1000"] --> B["Alice transfers 1000 to Bob"]
    B --> C["Bob's deposit becomes 1100 before interest is taken"]
    C --> D["VULN 1100 times 0.4 is 440"]
    D --> E["The extra above the 40 on his old balance is 400"]
    B --> F["Control takes interest on the 100 he already held"]
    F --> G["Interest is 40 and the 1000 still moves"]
```

## TL;DR

The pool index is 1.5. Bob holds 100 deposited at index 1.1. Alice holds 1000 at the current index and transfers all of it to Bob. The quoted update adds the 1000 onto Bob's deposit first, then computes interest with Bob's old index:

`1100 * (1.5 - 1.1) = 440`.

Interest on the balance he already held is `100 * 0.4 = 40`. The fixed transfer uses that prior balance, returns 40, and still delivers the 1000. The extra interest is 400.

## The vulnerable code

```solidity
deposits[to] += amount;
uint256 idx = indexes[to];
interest = deposits[to] * (poolIndex - idx) / 1 ether; // @> VULN: the tokens that just arrived earn Bob's old index gap
```

The sender side is the quoted debit, which does not mint the sender's accrued interest before the balance changes:

```solidity
if (from != address(0) && from != to) {
    deposits[from] -= amount;
}
```

## Impact

The recipient is minted interest on tokens they did not hold across the index gap. In the published numbers that is 440 instead of 40, so 400 of interest is created by the transfer.

## Fix

**Settle interest on the balances held before the transfer, then move the tokens.** `transfer` settles the sender's accrued interest and moves her index to the pool index before the debit. It then takes the recipient's interest on the deposit he held before the transfer, moves his index to the pool index, and only then adds the incoming amount. The existing storage layout and interface are unchanged; the sender's settled interest is recorded in one appended variable, `senderInterest`.

```diff
     function transfer(address from, address to, uint256 amount) external returns (uint256 interest) {
         if (from != address(0) && from != to) {
+            senderInterest = deposits[from] * (poolIndex - indexes[from]) / 1 ether; // FIX: settle the sender's accrued interest first
+            indexes[from] = poolIndex;
             deposits[from] -= amount;
             senderLeft = deposits[from];
         }
-        deposits[to] += amount;
-        credited = deposits[to];
         uint256 idx = indexes[to];
         storedIndex = idx;
-        interest = deposits[to] * (poolIndex - idx) / 1 ether; // @> VULN: the tokens that just arrived earn Bob's old index gap
+        interest = deposits[to] * (poolIndex - idx) / 1 ether; // FIX: only the balance held before the transfer earns the gap
+        indexes[to] = poolIndex; // FIX: the arriving tokens start at the current index
+        deposits[to] += amount;
+        credited = deposits[to];
         lastInterest = interest;
         paid = interest;
     }
+
+    uint256 public senderInterest; // FIX: appended slot, the sender's interest settled at the transfer
 }
```

**Why it stops the exploit.** The over-mint comes from multiplying Bob's old index gap by a deposit that already includes the 1000 Alice sent. With the fix the interest is taken while his deposit is still 100: `100 * (1.5 - 1.1) = 40`. His index then moves to 1.5 and the 1000 is added, so he holds 1100 and the incoming tokens carry no old gap. The run's check that it got 440 (`require(interest == 440 ether, "440 interest")`) reverts, the whole run is rolled back and no EXTRA-INTEREST is marked. A fresh address with an old index and a zero balance also earns nothing when tokens pass through it, which closes the chained-transfer drain the finding describes.

**Provenance.** Pashov Audit Group's recommendation for finding C-04 of the Regnum Aurum review (2025-06-26, marked Resolved): compute and settle interest for the sender and the recipient before changing deposits or indexes, leave the transferred amount out of the recipient's interest, update both indexes, then move the deposits. The protocol's fix commit is in a private repository and the report is no longer published in pashov/audits, so the patch implements the recommendation in this PoC's `DEToken` model. The recommendation's `balanceOf` change has no counterpart here: the model has no `balanceOf`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los.sol](patch/src/test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los.sol);
[test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los_patch.sol](test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_interest_uses_the_post_transfer_balance` (control, original code) | PASS: 440 of interest, 400 EXTRA-INTEREST marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `440 interest`; on the same state Bob is credited 40, holds 1100, index 1.5 |
| `test_patched_transferSettlesBothSides` (functionality) | PASS: Alice at index 1.2 sending 400 settles 300 for her, Bob gets 40; sending 500 back at the same index pays 0 on both sides |
| `test_patched_chainedTransfersMintNothing` (functionality) | PASS: 1000 sent through two fresh addresses with index 1.0 earns 0 per hop; total deposits stay 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed token. "Go to the fix" stops on the interest line, where Bob's deposit is still the 100 he held.

## How to reproduce

```bash
cd 66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los_exp
forge test -vv
```

`test_exploit_interest_uses_the_post_transfer_balance` asserts 440. `test_control_interest_uses_the_prior_balance` asserts 40 and a Bob deposit of 1100.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los.md
- Pashov report: Regnum Aurum security review, 2025-06-26
