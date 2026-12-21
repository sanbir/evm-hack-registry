# Valantis STEX deposit mints extra shares off a stale pending withdrawal

> **Vulnerability classes:** vuln/logic/share-calculation · vuln/arithmetic/stale-accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A deposit of 18 mints 27 shares. With the pending LP withdrawal updated, the same deposit mints 18 |
| **Vulnerable contract** | `AMM.deposit` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `amountToken1PendingLPWithdrawal` stays 12 after 6 of token1 has arrived |

```mermaid
flowchart TD
    A["reserve1 is 18, pending unstaking is 6, pending LP withdrawal is still 12"] --> B["Deposit of 18 reads total assets as 18 plus 6 minus 12"]
    B --> C["VULN the denominator is 12"]
    C --> D["18 times 18 over 12 mints 27 shares"]
    B --> E["Control uses the updated pending withdrawal of 6"]
    E --> F["The denominator is 18 and the deposit mints 18"]
```

## TL;DR

Share minting uses `reserve1 + amountToken0PendingUnstaking - amountToken1PendingLPWithdrawal`. The pending LP withdrawal is left at 12 after 6 of native token1 has arrived, while pending unstaking is already 6.

Reserves are 18 and supply is 18. The stale denominator is `18 + 6 - 12 = 12`. A deposit of 18 mints `18 * 18 / 12 = 27` shares. Updating the pending withdrawal to 6 makes the denominator 18 and mints 18. The extra mint is 9 shares.

## The vulnerable code

```solidity
uint256 total = reserve1Pool + pending0 - pending1; // @> VULN: pendingLP is still 12, so total assets are 12 instead of 18
shares = amount * supply / total;
```

## Impact

The depositor is credited 27 shares against a pool that should have credited 18. The 9 extra shares claim more of the pool than the 18 deposited.

## Fix

**Price deposits with a live pending LP withdrawal.** `deposit` now takes `pending1` from `amountToken1PendingLPWithdrawal()`, which subtracts surplus native token1 from the stored pending amount. Existing storage slots and the `deposit` interface are unchanged; `excessNative` is appended. This is the getter Valantis shipped on `stHYPEWithdrawalModule` ([current source](https://github.com/ValantisLabs/valantis-stex/blob/main/src/withdrawal-modules/stHYPEWithdrawalModule.sol)): the stored pending amount minus `_getExcessNativeBalance()`, the same pattern `amountToken0PendingUnstaking()` already used. Current `STEXAMM.deposit` also calls `update()` first.

```diff
     uint256 public lastTotal;
+    // Surplus native token1 that arrived before update(). This reduction has no
+    // ETH balance; 6 ether is the amount the PoC comments say has arrived.
+    uint256 public excessNative = 6 ether;
 
     // Quoted deposit denominator: reserve1 + pending unstaking - pending LP withdrawal.
     function deposit(address to, uint256 amount) external returns (uint256 shares) {
         uint256 reserve1Pool = reserve1;
         lastReserve = reserve1Pool;
         uint256 pending0 = pendingUnstaking;
         lastPending0 = pending0;
-        uint256 pending1 = pendingLP;
+        uint256 pending1 = amountToken1PendingLPWithdrawal();
         lastPending1 = pending1;
-        uint256 total = reserve1Pool + pending0 - pending1; // @> VULN: pendingLP is still 12, so total assets are 12 instead of 18
+        uint256 total = reserve1Pool + pending0 - pending1; // FIX: live pending LP is 6, so total assets are 18
         lastTotal = total;
         shares = amount * supply / total;
         sharesOf[to] += shares;
         supply += shares;
         reserve1 += amount;
         lastShares = shares;
     }
+
+    // Live pending LP withdrawal: stored pending minus surplus native token1,
+    // matching stHYPEWithdrawalModule.amountToken1PendingLPWithdrawal().
+    function amountToken1PendingLPWithdrawal() public view returns (uint256) {
+        uint256 excessNativeBalance = excessNative;
+        uint256 amountToken1PendingLPWithdrawalCache = pendingLP;
+        if (amountToken1PendingLPWithdrawalCache > excessNativeBalance) {
+            return amountToken1PendingLPWithdrawalCache - excessNativeBalance;
+        }
+        return 0;
+    }
 }
```

**Why it stops the exploit.** The run deposits 18 against reserves of 18, supply of 18, pending unstaking of 6, and stored pending LP of 12. Surplus native token1 is 6, so the live getter returns 6, total assets are 18, and the deposit mints 18 shares. `require(minted == 27 ether, "27 shares")` reverts, the run rolls back, and the sink is not credited 9 extra shares. The stored `pendingLP` stays 12.

**Provenance.** Hexens VLTS3-5 recommended calling `update()` on every deposit or withdrawal, or adding a getter that keeps `amountToken1PendingLPWithdrawal` current ([Hexens report](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2025-03-17-Valantis.md)). The public module source already contains that getter. This reduction has no native-balance field, so `excessNative` stands in for surplus native token1 and is initialized to the 6 ether the PoC comments say has arrived. `AMMFixed` is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be.sol](patch/src/test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be.sol); [test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be_patch.sol](test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stale_pending_mints_27` (control, original code) | PASS: deposit of 18 mints 27 shares, sink credited 9 extra |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `27 shares`; replay mints 18, live pending 6, denominator 18, stored pending still 12 |
| `test_patched_depositMintsFairShares` (honest deposits) | PASS: Alice mints 18, Bob mints 18, supply 54, live pending still 6 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same deposit against the fixed AMM. "Go to the fix" stops on the live pending-LP read that returns 6.

## How to reproduce

```bash
cd 56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be_exp
forge test -vv
```

`test_exploit_stale_pending_mints_27` asserts 27 shares. `test_control_updated_pending_mints_18` asserts 18.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be.md
- Hexens report: Valantis, 2025-03-17
