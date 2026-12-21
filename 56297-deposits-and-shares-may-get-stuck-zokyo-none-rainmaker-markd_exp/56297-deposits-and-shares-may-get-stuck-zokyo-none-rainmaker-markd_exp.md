# Rainmaker — transferring TimeLockPool shares sticks both the deposit and the shares

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update · vuln/logic/missing-check
>
> **Reproduction:** Local Foundry reproduction. Share `transfer` does not rewrite `depositsOf`. No fork. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd.md -->
<!-- date: 2021-12 -->

## Root cause

`deposit` pushes a `Deposit` onto `depositsOf[receiver]` and mints the same amount of shares. `transfer` moves only the share balance. After maturity:

- user1 still has the `Deposit` but no shares, so `withdraw` reverts on the share burn and the tokens stay in the pool
- user2 has the shares and an empty `depositsOf` array, so `withdraw` reverts `"Deposit does not exist"`

User2 is a contract with no share-transfer function, so the shares cannot be sent back.

```solidity
// @> VULN:
shareBalance[msg.sender] -= amount;
shareBalance[to] += amount;
```

Duration is 0, so the lock is already mature in this block. The failure is the missing deposit migration, not a time skip.

## Attack path

```mermaid
flowchart TD
    A["User1 deposits 1000 tokens and receives shares"] --> B["User1 transfers the shares to a contract"]
    B --> C["depositsOf stays on user1"]
    C --> D["User1 withdraw reverts with no shares"]
    D --> E["User2 withdraw reverts with an empty deposit array"]
    E --> F["1000 tokens remain in the pool"]
```

## PoC

Both withdraw attempts return false. Pool balance is 1000 tokens. User2 holds 1000 shares.

The fixed pool moves `depositsOf` with the shares. User2 then withdraws the 1000 tokens and the pool is empty.

```bash
cd 56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd_exp
forge test -vv
```

## Remediation

On transfer, move the sender's `Deposit` entries to the recipient, or make the pool non-transferable. The client later said only non-transferable pools would be used.

## Fix

**Move TimeLockPool deposits with the shares on transfer.** `transfer` still debits and credits `shareBalance`, then rewrites `depositsOf`: it moves a subset of `Deposit` entries whose `shareAmount`s sum to the transferred amount from the sender to the recipient. A self-transfer leaves `depositsOf` unchanged. Storage layout and the external interface stay the same. `TimeLockPoolFixed` in the PoC file is unchanged.

```diff
-    /// Share transfer. depositsOf is NOT rewritten for either side.
+    /// Share transfer. Matching Deposit entries move with the shares.
     function transfer(address to, uint256 amount) external returns (bool) {
         require(shareBalance[msg.sender] >= amount, "shares");
-        // @> VULN:
         shareBalance[msg.sender] -= amount;
         shareBalance[to] += amount;
+        // FIX: move a Deposit subset whose shareAmounts sum to `amount`.
+        // A self-transfer leaves depositsOf unchanged.
+        if (to != msg.sender && amount != 0) {
+            _moveMatchingDeposits(to, amount);
+        }
         transfers += 1;
         depositsLeftOnSender = depositsOf[msg.sender].length;
         return true;
     }
+
+    /// Move a subset of the sender's deposits whose shareAmounts sum to `amount`.
+    function _moveMatchingDeposits(address to, uint256 amount) internal {
+        uint256 n = depositsOf[msg.sender].length;
+        require(n > 0, "TimeLockPool.transfer: deposits");
+        bool[] memory take = new bool[](n);
+        uint256 total;
+        for (uint256 i; i < n; ++i) {
+            total += depositsOf[msg.sender][i].shareAmount;
+        }
+        if (total == amount) {
+            for (uint256 i; i < n; ++i) take[i] = true;
+        } else {
+            require(_fillSubset(0, amount, take), "TimeLockPool.transfer: deposit shares");
+        }
+        for (uint256 i; i < n; ++i) {
+            if (take[i]) depositsOf[to].push(depositsOf[msg.sender][i]);
+        }
+        uint256 kept;
+        for (uint256 i; i < n; ++i) {
+            if (!take[i]) {
+                if (kept != i) depositsOf[msg.sender][kept] = depositsOf[msg.sender][i];
+                ++kept;
+            }
+        }
+        while (depositsOf[msg.sender].length > kept) {
+            depositsOf[msg.sender].pop();
+        }
+    }
+
+    function _fillSubset(uint256 i, uint256 remaining, bool[] memory take) internal view returns (bool) {
+        if (remaining == 0) return true;
+        if (i >= take.length) return false;
+        uint256 shareAmount = depositsOf[msg.sender][i].shareAmount;
+        if (shareAmount <= remaining) {
+            take[i] = true;
+            if (_fillSubset(i + 1, remaining - shareAmount, take)) return true;
+            take[i] = false;
+        }
+        return _fillSubset(i + 1, remaining, take);
+    }
```

**Why it stops the exploit.** User1 deposits 1000 tokens and transfers the 1000 shares to the sink. The patched `transfer` pushes that `Deposit` onto `depositsOf[user2]` and clears it from user1. User2's `withdraw` then burns the shares and pays the 1000 tokens out, so the pool balance is 0. `Exploit.run()` records `user2Withdrew == true` and reverts on `require(!user2Withdrew, "user2")`. A deposit followed by `withdraw` with no transfer still returns the tokens. After deposits of 500 then 1000, transferring 1000 shares moves the later lock, and the recipient withdraws those 1000 tokens. A self-transfer of 500 after the same two deposits leaves both `Deposit` entries and the 1500 share balance in place.

**Provenance.** Zokyo's recommendation was to rewrite the deposits of both users during transfer ([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2021-12-29-Rainmaker.md)). The client later said only non-transferable pools would be used; that was an operational response, not a shipped code change. The patch applies the recommendation and moves a subset of deposits whose `shareAmount`s sum to the transferred amount, so a later lock can move even when an earlier smaller lock does not fit. A self-transfer leaves `depositsOf` unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd.sol](patch/src/test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd.sol); [test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd_patch.sol](test/56297-deposits-and-shares-may-get-stuck-zokyo-none-rainmaker-markd_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transfer_sticks_deposit_and_shares` (control, original code) | PASS: both withdraws fail; 1000 tokens stay in the pool; user2 holds 1000 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `user2`; replayed transfer lets the recipient withdraw; pool balance 0 |
| `test_patched_depositAndWithdrawStillWork` (honest deposit and withdraw) | PASS: 1000 tokens returned, pool empty |
| `test_patched_transferMovesDepositToRecipient` (transfer then recipient withdraw) | PASS: deposit leaves the sender; recipient withdraws 1000 tokens |
| `test_patched_transferLaterDepositWhenEarlierIsSmaller` (500 then 1000, transfer 1000) | PASS: recipient receives the 1000 deposit and withdraws 1000 tokens |
| `test_patched_selfTransferKeepsDeposits` (500 then 1000, self-transfer 500) | PASS: deposits stay 500 and 1000; share balance stays 1500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the `depositsOf[to].push` that moves the `Deposit` with the shares.

## References

- AuditVault finding 56297
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2021-12-29-Rainmaker.md
