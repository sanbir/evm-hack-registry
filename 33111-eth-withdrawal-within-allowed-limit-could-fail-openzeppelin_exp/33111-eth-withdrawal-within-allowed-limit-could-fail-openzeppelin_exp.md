# zkSync Mailbox rejects an ETH withdrawal that is still inside the daily cap

> **Vulnerability classes:** vuln/logic/withdrawal-limit · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin.md -->
<!-- date: 2023-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 40 ETH stays in the mailbox. The opening balance is 1000 ETH, so the 10 percent daily cap is 100 ETH. After a 60 ETH withdrawal the next 40 ETH reverts |
| **Vulnerable contract** | `Mailbox.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Daily cap multiplies the live balance instead of the balance at the start of the window |

```mermaid
flowchart TD
    A["Mailbox holds 1000 ETH and the factor is 10"] --> B["First withdraw of 60 ETH is inside 100 ETH"]
    B --> C["Balance is now 940 ETH"]
    C --> D["VULN cap becomes 94 ETH"]
    D --> E["Second withdraw of 40 ETH makes used = 100 and reverts"]
    C --> F["Control snapshots 1000 ETH when the window opens"]
    F --> G["Both withdrawals pay and 900 ETH remains"]
```

## TL;DR

`withdraw` computes the daily cap as `withdrawalFactor * address(this).balance / 100`. The balance already excludes withdrawals from earlier in the same window.

A mailbox seeded with 1000 ETH has a 100 ETH cap. The first call sends 60 ETH. The balance is then 940 ETH, so the next cap is 94 ETH. A further 40 ETH makes `used` equal 100, and `100 <= 94` reverts. Those 40 ETH stay in the contract. Together the two calls are exactly 10 percent of the opening balance.

The fixed mailbox stores `address(this).balance` when the window id changes and divides that snapshot. Both calls succeed and the mailbox holds 900 ETH.

## The vulnerable code

```solidity
lastCap = (withdrawalFactor * address(this).balance) / 100; // @> VULN: cap uses the post-withdrawal balance
lastUsed = amount + withdrawnAmountInWindow;
emit CapChecked(lastCap, lastUsed);
require(lastUsed <= lastCap, "w4");
```

The quoted Mailbox check is `_amount + s.withdrawnAmountInWindow <= (limitData.withdrawalFactor * address(this).balance) / 100`.

## Impact

A withdrawal that is inside the published daily limit fails because an earlier withdrawal in the same window reduced `address(this).balance`. In this run, 40 ETH of the 100 ETH opening cap cannot leave.

## Fix

**Compute the daily ETH cap from the balance at the start of the window.** `withdraw` stores
`address(this).balance` in a new `snapshotBalance` when a new window opens and computes the cap
from that snapshot instead of the live balance. The new variable is declared after `lastUsed`, so
the existing storage layout is unchanged; the interface only gains the `snapshotBalance` getter.

```diff
     uint256 public lastCap;
     uint256 public lastUsed;
     event CapChecked(uint256 cap, uint256 used);
-
+    uint256 public snapshotBalance; // FIX: balance at the start of the current window (appended slot)
     function seed() external payable {}
 
     function withdraw(uint256 amount) external {
         uint256 window = block.timestamp / 1 days;
         if (window != lastWindow) {
             lastWindow = window;
             withdrawnAmountInWindow = 0;
+            snapshotBalance = address(this).balance; // FIX: snapshot when the window opens
         }
-        // Quoted Mailbox check: factor times address(this).balance, not the balance at window open.
-        lastCap = (withdrawalFactor * address(this).balance) / 100; // @> VULN: cap uses the post-withdrawal balance
+        lastCap = (withdrawalFactor * snapshotBalance) / 100; // FIX: cap from the opening balance, not the live one
         lastUsed = amount + withdrawnAmountInWindow;
         emit CapChecked(lastCap, lastUsed);
         require(lastUsed <= lastCap, "w4");
```

**Why it stops the exploit.** The bug is that the 60 ETH paid out earlier in the window lowers the
base of the cap from 1000 ETH to 940 ETH, so the second check is against 94 ETH. With the fix the
snapshot taken when the window opened stays at 1000 ETH, the second cap is still 100 ETH, and
60 + 40 = 100 ETH passes. The 40 ETH is paid, so the run's own check that it was blocked
(`require(blocked)`) reverts with `second withdrawal paid` and nothing is marked as locked. The
same two withdrawals made directly against the patched mailbox both pay and leave 900 ETH.

**Provenance.** OpenZeppelin's recommendation: record `address(this).balance` when the window is
reset and use it as the base of the daily limit. Matter Labs resolved the finding differently: it
removed the ETH withdrawal limit altogether
([era-contracts commit 6365a8b](https://github.com/matter-labs/era-contracts/commit/6365a8bbe412ff0a526905d4d87e78da5cb072e8),
PR #60, which also put `finalizeEthWithdrawal` behind the allow list). In this model the cap is the
only check in `withdraw`, so deleting it would leave an unlimited withdrawal rather than a correct
limit. The patch therefore applies the recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin.sol](patch/src/test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin.sol);
[test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin_patch.sol](test/33111-eth-withdrawal-within-allowed-limit-could-fail-openzeppelin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_withdrawal_inside_the_opening_cap_reverts` (control, original code) | PASS: 940 ETH left in the mailbox, only 60 ETH counted, 40 ETH marked as locked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `second withdrawal paid`, 0 marked as locked; direct 60 + 40 ETH withdrawals both pay, second cap 100 ETH, 900 ETH remains |
| `test_patched_dailyCapStillEnforced` (functionality) | PASS: 100 ETH + 1 wei reverts with `w4`; after 100 ETH a further 1 wei reverts; next day the snapshot is 900 ETH and the cap 90 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed mailbox. "Go to the fix" stops on the second cap computation, which now
gives 100 ETH instead of 94 ETH.
