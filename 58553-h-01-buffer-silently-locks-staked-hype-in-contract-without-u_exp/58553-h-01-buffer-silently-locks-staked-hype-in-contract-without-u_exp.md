# Kinetiq: cancelling a buffer withdrawal then redelegating locks 15 HYPE

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u.md -->
<!-- date: 2025-04 -->


A user queues a 15 HYPE withdrawal against a 20 HYPE buffer. `queueWithdrawal` reduces `hypeBuffer` to 5 but leaves the HYPE in the contract. `cancelWithdrawal` returns the kHYPE and adds 15 to `_cancelledWithdrawalAmount` without restoring the buffer. `redelegateWithdrawnHYPE` then zeroes that counter and `sendCDeposit`s the 8-decimal amount. No value is sent to L1, so 15 HYPE stays in the contract and is tracked by nothing.

```solidity
hypeBuffer = currentBuffer - amountFromBuffer; // 20 -> 5, HYPE still here
_cancelledWithdrawalAmount += hypeAmount;      // cancel does not restore the buffer
_cancelledWithdrawalAmount = 0;
l1Write.sendCDeposit(uint64(truncatedAmount)); // @> VULN: accounting moves, value does not
```

## Diagrams

```mermaid
flowchart TD
    A["Buffer holds 20 HYPE"] --> B["User queues a 15 HYPE withdrawal"]
    B --> C["Buffer falls to 5 and the HYPE stays in the contract"]
    C --> D["Manager cancels and returns kHYPE"]
    D --> E["Cancelled counter records 15 and the buffer stays at 5"]
    E --> F["Redelegate calls sendCDeposit and clears the counter"]
    F --> G["15 HYPE is left in the contract and tracked by nothing"]
```

## Impact

The contract balance is still 20 HYPE. `hypeBuffer` is 5, the queue is 0, and `_cancelledWithdrawalAmount` is 0. `untracked()` is 15 HYPE. The fixed cancel puts those 15 HYPE back into the buffer, so `untracked()` is 0.

## Fix

**Return the buffered part of a cancelled withdrawal to the buffer.** `queueWithdrawal` now
records how much of each request the buffer paid (a new mapping appended after the last state
variable), and `cancelWithdrawal` adds that amount back to `hypeBuffer`. Only the part taken from
the validator still goes to `_cancelledWithdrawalAmount` for `redelegateWithdrawnHYPE`. The
existing variables, the interface and `redelegateWithdrawnHYPE` itself are unchanged.

```diff
     mapping(address => mapping(uint256 => WithdrawalRequest)) private _withdrawalRequests;
+    mapping(address => mapping(uint256 => uint256)) private _withdrawalFromBuffer; // FIX: part of each request the buffer paid
 
     function queueWithdrawal(uint256 hypeAmount) external returns (uint256 withdrawalId) {
         kHYPE.transferFrom(msg.sender, address(this), hypeAmount);
-        _withdrawFromValidator(hypeAmount, OperationType.UserWithdrawal);
+        uint256 fromValidator = _withdrawFromValidator(hypeAmount, OperationType.UserWithdrawal);
         withdrawalId = ++nextId;
         _withdrawalRequests[msg.sender][withdrawalId] = WithdrawalRequest(hypeAmount, hypeAmount, 0);
+        _withdrawalFromBuffer[msg.sender][withdrawalId] = hypeAmount - fromValidator; // FIX: still held here
         totalQueuedWithdrawals += hypeAmount;
     }
 
     function cancelWithdrawal(address user, uint256 withdrawalId) external {
         ...
+        uint256 fromBuffer = _withdrawalFromBuffer[user][withdrawalId];
         delete _withdrawalRequests[user][withdrawalId];
+        delete _withdrawalFromBuffer[user][withdrawalId];
         totalQueuedWithdrawals -= hypeAmount;
 
         kHYPE.transfer(user, kHYPEAmount + kHYPEFee);
 
-        _cancelledWithdrawalAmount += hypeAmount;
+        hypeBuffer += fromBuffer; // FIX: the buffered HYPE never left, so it goes back to the buffer
+        _cancelledWithdrawalAmount += hypeAmount - fromBuffer; // only the rest is redelegated
     }
```

**Why it stops the exploit.** The 15 HYPE goes missing because the cancel hands an amount that
never left the contract to `redelegateWithdrawnHYPE`, which clears the counter and only writes a
`sendCDeposit`. With the fix the cancel puts the 15 buffered HYPE back (`hypeBuffer` 5 → 20) and
adds 15 − 15 = 0 to `_cancelledWithdrawalAmount`. The run's `redelegateWithdrawnHYPE()` then
reverts with `No cancelled withdrawals`, no cDeposit is recorded, and the whole run is rolled
back. Run step by step, the patched manager ends with a 20 HYPE balance, a 20 HYPE buffer, an
empty queue and `untracked()` = 0.

**Provenance.** Code4rena's recommendation for H-01: re-bump the buffer when a withdrawal taken
from it is cancelled (or move the HYPE to L1 first). Kinetiq disputed the finding and answered
with operational options (set the target buffer to zero, or use `redelegateWithdrawnHYPE`); the
[report](https://code4rena.com/reports/2025-04-kinetiq) links no fix commit for it. The patch
implements the re-bump. It restores only the part the buffer paid, not the whole request as the
PoC's `StakingManagerFixed` control does: when a request is larger than the buffer, the rest is
taken from the validator, and crediting it to the buffer would overstate the HYPE held here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u.sol](patch/src/test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u.sol);
[test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u_patch.sol](test/58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fifteen_hype_untracked` (control, original code) | PASS: buffer left at 5, balance 20, cDeposit of 15e8, 15 HYPE untracked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `No cancelled withdrawals`; step by step, cancel restores the buffer to 20, `untracked()` is 0, no cDeposit |
| `test_patched_partialBufferCancelSplitsCorrectly` (functionality) | PASS: 15 HYPE request against a 10 HYPE buffer; cancel restores 10 to the buffer and redelegates 5 (cDeposit 5e8); `untracked()` is 0 |
| `test_patched_queueAndCancelStillWork` (functionality) | PASS: two queued requests (4 and 8) draw the buffer to 8; each cancel restores its own part, back to 20 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the line in `cancelWithdrawal` that
puts the 15 HYPE back into the buffer.

## PoC

```bash
cd 58553-h-01-buffer-silently-locks-staked-hype-in-contract-without-u_exp
forge test -vv
```

