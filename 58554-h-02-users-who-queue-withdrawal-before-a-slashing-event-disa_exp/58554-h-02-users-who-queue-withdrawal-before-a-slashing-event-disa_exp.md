# Kinetiq pays a queued withdrawal the pre-slash HYPE amount and leaves the later stake at 0

> **Vulnerability classes:** vuln/logic/stale-state · vuln/defi/withdrawal

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa.md -->
<!-- date: 2025-04 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 75 HYPE is paid to the withdrawal queued before the slash. The later 20 kHYPE is quoted at 21428571428571428571 wei and receives 0. The post-slash reserve was 75 HYPE for 70 kHYPE |
| **Vulnerable contract** | `StakingManager.confirmWithdrawal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `confirmWithdrawal` pays `hypeAmount` stored by `queueWithdrawal` |

```mermaid
flowchart TD
    A["50 kHYPE is queued while 70 kHYPE maps to 105 HYPE"] --> B["queueWithdrawal stores hypeAmount of 75 HYPE"]
    B --> C["Slash burns 30 HYPE and the reserve is 75"]
    C --> D["Later 20 kHYPE is quoted at about 21.43 HYPE"]
    D --> E["VULN confirm pays the stored 75 and the reserve is 0"]
    C --> F["Control quotes again inside confirmWithdrawal"]
    F --> G["Early receives 53.57 HYPE and late receives 21.43 HYPE"]
```

## TL;DR

`queueWithdrawal` stores `hypeAmount = kHYPEToHYPE(postFeeKHYPE)` on the request. `confirmWithdrawal` loads that stored number and transfers it. The quote is not redone.

At 105 HYPE for 70 kHYPE, 50 kHYPE snapshots to 75 HYPE. A slash burns 30 HYPE, so 75 HYPE remains for 70 kHYPE. The early confirm still pays 75. The later 20 kHYPE was quoted, after the slash, at 21428571428571428571 wei. Its confirm reverts because the contract balance is 0.

HYPE is an 18-decimal token standing in for native HYPE. The stored amount, the balance check, and the transfer are the quoted confirm path.

The fixed confirm ignores the stored `hypeAmount` and calls `kHYPEToHYPE` again. The early user receives 53571428571428571428 wei and the later user receives 21428571428571428572 wei. Those sum to the 75 HYPE left after the slash.

## The vulnerable code

```solidity
uint256 hypeAmount = kHYPEToHYPE(postFeeKHYPE);
kHYPE.transferFrom(msg.sender, address(this), kHYPEAmount);
_withdrawalRequests[msg.sender][withdrawalId] = WithdrawalRequest({
    hypeAmount: hypeAmount,
    kHYPEAmount: postFeeKHYPE,
    kHYPEFee: kHYPEFee,
    timestamp: block.timestamp
});
```

```solidity
uint256 amount = _processConfirmation(msg.sender, withdrawalId);
require(hype.balanceOf(address(this)) >= amount, "Insufficient contract balance");
totalHYPE -= amount; // @> VULN: subtracts the pre-slash hypeAmount stored at queue time
hype.transfer(msg.sender, amount);
```

## Impact

The early withdrawer takes the entire post-slash reserve, 75 HYPE. The 20 kHYPE queued afterward cannot be paid. Under the recomputed rate that 20 kHYPE is worth 21428571428571428571 wei, and it receives none of it.

## Fix

**Quote the HYPE payout at confirm time instead of paying the amount stored at queue time.**
`_processConfirmation` now returns `kHYPEToHYPE(request.kHYPEAmount)`, the request's kHYPE
priced at the live `totalHYPE / totalKHYPE`, instead of the `hypeAmount` that `queueWithdrawal`
stored. The quote is taken before the request's kHYPE is burned. The other changed lines are
comments. Storage layout and interface are unchanged, and `queueWithdrawal` still stores
`hypeAmount`, but the payout no longer uses it.

```diff
     function _processConfirmation(address user, uint256 withdrawalId) internal returns (uint256 amount) {
         WithdrawalRequest memory request = _withdrawalRequests[user][withdrawalId];
-        amount = request.hypeAmount;
+        amount = kHYPEToHYPE(request.kHYPEAmount); // FIX: quote at the live rate, not the hypeAmount stored at queue time
         require(amount > 0, "No valid withdrawal request");
         kHYPE.burn(request.kHYPEAmount);
         totalKHYPE -= request.kHYPEAmount;
         delete _withdrawalRequests[user][withdrawalId];
     }
 
-    // Quoted confirmWithdrawal: pays the stored hypeAmount, not a fresh quote.
+    // confirmWithdrawal pays the amount _processConfirmation quotes at confirm time.
     function confirmWithdrawal(uint256 withdrawalId) external {
         uint256 amount = _processConfirmation(msg.sender, withdrawalId);
         require(amount > 0, "No valid withdrawal request");
         require(hype.balanceOf(address(this)) >= amount, "Insufficient contract balance");
-        totalHYPE -= amount; // @> VULN: subtracts the pre-slash hypeAmount stored at queue time
-        // amount is the hypeAmount stored at queue time, before the slash.
+        totalHYPE -= amount; // the request's share of the reserve as it is now, after any slash
+        // amount is kHYPEToHYPE(request.kHYPEAmount) at confirm time.
         hype.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** The attack relies on the early confirm paying the 75 HYPE quoted
before the slash, which is the whole 75 HYPE reserve left after it. With the fix that confirm
quotes 50 kHYPE at 75 HYPE per 70 kHYPE and pays 53571428571428571428 wei. 21428571428571428572
wei stays in the contract. The later 20 kHYPE confirm then succeeds and is paid exactly that. The
two payouts add up to the 75 HYPE reserve. `Exploit.run()` requires the early confirm to have
taken 75 HYPE, so it reverts with `early took 75` and the run is rolled back. Without a slash
the patched confirm still pays the queued rate (75 HYPE for 50 kHYPE at 1.5).

**Provenance.** The Code4rena report's
[recommended mitigation](https://code4rena.com/reports/2025-04-kinetiq) for H-02 is to stop
using the stored `hypeAmount` when confirming and to recalculate with the current ratio.
Kinetiq disputed the finding. Its argument is that queued assets leave the validator, so the
rate stays fixed until confirmation. The report lists no fix commit or mitigation review for
this finding. The patch applies the recommendation in place, inside `_processConfirmation`,
which the quoted `confirmWithdrawal` already calls for the amount. It is the same rule as the
PoC's own `StakingManagerFixed` control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa.sol](patch/src/test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa.sol);
[test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa_patch.sol](test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa_patch.sol)
runs the same `Exploit` against it, then replays its steps one by one.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_preslash_queue_takes_the_whole_reserve` (control, original code) | PASS: early confirm paid 75 HYPE, later 20 kHYPE quoted at 21428571428571428571 wei and its confirm reverts, reserve 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `early took 75`; replayed steps pay 53571428571428571428 and 21428571428571428572 wei, which sum to 75 HYPE |
| `test_patched_withdrawalWithoutSlashPaysQueuedRate` (functionality) | PASS: no slash, 50 kHYPE pays 75 HYPE and 20 kHYPE pays 30 HYPE; a second confirm of the same id reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `StakingManager`. "Go to the fix" stops on the line in
`_processConfirmation` where the early confirm is quoted at the post-slash rate.
