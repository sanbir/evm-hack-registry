# Autonomint: anyone can set downsideProtected and freeze a 100 token CDS deposit

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/arithmetic/underflow`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Depositor cannot withdraw 100 tokens after downsideProtected is set to 101 |
| **Vulnerable contract** | `CDS.updateDownsideProtected` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Permissionless addition to `downsideProtected` underflows the deposit total |

## TL;DR

`updateDownsideProtected` has no access control. It adds the caller's `uint128` to `downsideProtected`. `deposit` and `withdraw` subtract that value from `totalCdsDepositedAmount`. A depositor puts in 100 tokens. An attacker adds 101. The next withdraw underflows and reverts. The 100 tokens stay in CDS and the depositor's balance stays 0. With `downsideProtected` left at 0, the same withdraw returns the 100.

## Background

Sherlock, November 2024 Autonomint Colored Dollar V1, issue 624 (H-8). `CDS.updateDownsideProtected` is external. `_updateCurrentTotalCdsDepositedAmount` subtracts `downsideProtected` from both deposit totals and then zeroes it. That helper runs on deposit and withdraw. A value above the live total reverts both, so deposited assets cannot move.

## The vulnerable code

```solidity
function updateDownsideProtected(uint128 downsideProtectedAmount) external {
    downsideProtected += downsideProtectedAmount; // @> VULN: no access control
}

function _updateCurrentTotalCdsDepositedAmount() private {
    if (downsideProtected > 0) {
        totalCdsDepositedAmount -= downsideProtected; // underflows when downside exceeds deposits
        totalCdsDepositedAmountWithOptionFees -= downsideProtected;
        downsideProtected = 0;
    }
}
```

```diff
 function updateDownsideProtected(uint128 downsideProtectedAmount) external {
+    require(msg.sender == admin, "admin");
     downsideProtected += downsideProtectedAmount;
 }
```

## Root cause

The setter is permissionless, and the value it writes is later subtracted from a total that users can only increase by depositing. Nothing caps `downsideProtected` at `totalCdsDepositedAmount`. Once it is larger, every core call that runs the subtraction reverts, which is a permanent denial of service until the value is repaired by an upgrade.

## Preconditions

- `totalCdsDepositedAmount` is 100 tokens. That is one depositor's balance in this run.
- Anyone can call `updateDownsideProtected`. No role is checked.
- The attacker passes 101 ether, which fits in `uint128` and is greater than the deposit total.

## Attack walkthrough

1. The depositor supplies 100 tokens. The deposit succeeds because `downsideProtected` is still 0.
2. The attacker calls `updateDownsideProtected(101 ether)`.
3. The depositor calls `withdraw`.
4. `_updateCurrentTotalCdsDepositedAmount` computes `100 - 101` and reverts.
5. The low-level call reports failure.
6. CDS still holds 100 tokens. The depositor holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Depositor supplies 100 tokens"] --> B["totalCdsDepositedAmount is 100"]
    B --> C["VULN anyone adds 101 to downsideProtected"]
    C --> D["Withdraw subtracts 101 from 100"]
    D --> E["Underflow revert"]
    E --> F["100 tokens stay in CDS"]
    B --> G["Control with downside left at 0 returns the 100"]
```

## Impact

The depositor cannot withdraw. The 100 tokens are frozen in CDS for as long as `downsideProtected` stays above the deposit total. The same revert hits `deposit`, so new users cannot enter either. The control, which never calls the setter, returns the 100 tokens to the depositor and leaves CDS empty.

## Remediation

Restrict `updateDownsideProtected` to the admin, and reject an amount that would make `downsideProtected` larger than `totalCdsDepositedAmount`.

## Fix

**Restrict updateDownsideProtected to the borrowing contract.** `updateDownsideProtected` gets an
`onlyBorrowingContract` check. The borrowing contract is wired by the admin through a new
`setBorrowingContract`, as in the real CDS. The new `borrowing` slot is declared after the last
existing state variable, so the layout does not change. `deposit`, `withdraw` and
`_updateCurrentTotalCdsDepositedAmount` are untouched.

```diff
-    function updateDownsideProtected(uint128 downsideProtectedAmount) external {
-        downsideProtected += downsideProtectedAmount; // @> VULN: no access control; any caller can push this above totalCdsDepositedAmount
-        // FIX: require(msg.sender == admin)
+    function updateDownsideProtected(uint128 downsideProtectedAmount) external onlyBorrowingContract {
+        downsideProtected += downsideProtectedAmount; // FIX: only the borrowing contract can reach this line now
+        // FIX: onlyBorrowingContract, the modifier the real CDS uses for its other borrowing-only entry points
     }
@@
         token.transfer(msg.sender, amount);
     }
+
+    // FIX (appended after the last state variable, layout unchanged): the borrowing
+    // contract is the only legitimate caller of updateDownsideProtected. The admin
+    // wires it, as setBorrowingContract does in the real CDS.
+    address public borrowing;
+
+    modifier onlyBorrowingContract() {
+        require(msg.sender == borrowing, "CDS: only borrowing"); // FIX: any other caller reverts
+        _;
+    }
+
+    function setBorrowingContract(address _address) external {
+        require(msg.sender == admin, "CDS: only admin");
+        require(_address != address(0) && _address.code.length > 0, "CDS: EOA or zero address");
+        borrowing = _address;
+    }
 }
```

**Why it stops the exploit.** The attack needs an outside caller to add 101 to `downsideProtected`
while the deposit total is 100. With the fix, the attacker's `updateDownsideProtected(101 ether)`
reverts with `CDS: only borrowing` before the value changes. `run()` reverts with it, so the
deposit is rolled back too. `downsideProtected` stays 0, the depositor still holds its 100 tokens,
and a fresh deposit and withdraw return all 100.

**Provenance.** The Sherlock issue recommends access control on `updateDownsideProtected()`.
Autonomint confirmed the issue and Sherlock records it as fixed in Autonomint/Blockchain PR 15.
That repository is not public, so the shipped code could not be checked. In the
[audited code](https://github.com/sherlock-audit/2024-11-autonomint/blob/main/Blockchain/Blockchian/contracts/Core_logic/CDS.sol)
the only legitimate caller is the borrowing contract (`borrowing.sol` line 737). It calls the
function only when `getTotalCdsDepositedAmount()` covers the amount. CDS already has an
`onlyBorrowingContract` modifier and an admin-only `setBorrowingContract`, so the patch reuses that
pattern. The admin check shown under "The vulnerable code" would not block this PoC's model: the
`Exploit` deploys CDS and passes itself as `admin`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside.sol](patch/src/test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside.sol);
[test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside_patch.sol](test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_downside_underflow_locks_100` (control, original code) | PASS: `downsideProtected` 101, CDS keeps 100 tokens, depositor 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `CDS: only borrowing`; `downsideProtected` 0; deposit and withdraw return all 100 tokens |
| `test_patched_outsiderCannotSetDownside` | PASS: a direct call from an outside account reverts, a non-admin cannot wire the borrowing contract, and the depositor exits with 100 |
| `test_patched_borrowingCanUpdateDownside` (functionality) | PASS: the wired borrowing contract books 40; the next withdraw nets both totals to 60 and returns the depositor's 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed CDS. "Go to the fix" stops on the caller check that now reverts.

## How to reproduce

```bash
cd 45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside_exp
forge test -vv
```

`test_exploit_downside_underflow_locks_100` asserts `downsideProtected` of 101, a 100 token CDS balance, and a 0 depositor balance. `test_control_withdraw_succeeds_when_downside_is_unset` asserts a full withdrawal. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside.md
- Sherlock judging issue 624: https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/624
- Audited lines: https://github.com/sherlock-audit/2024-11-autonomint/blob/main/Blockchain/Blockchian/contracts/Core_logic/CDS.sol#L829-L839
