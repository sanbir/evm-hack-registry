# Peapods: an arbitrary pod drains PodUnwrapLocker

> **Vulnerability classes:** `vuln/input-validation/missing` · `vuln/logic/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 peas that an honest debond left in the locker |
| **Vulnerable contract** | `PodUnwrapLocker.debondAndLock` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | No pod allowlist, so one token listed twice is credited twice |

## TL;DR

`debondAndLock` takes any pod. The balance-delta loop credits every asset the pod returns. A pod that returns the same token twice records one incoming transfer on both slots. The caller supplies 100 peas, the lock stores 100 and 100, and the zero-cooldown withdraw pays 200. The 100 peas already in the locker from an honest debond are the extra 100.

## The vulnerable code

```solidity
for (uint256 i = 0; i < _tokens.length; i++) {
    _receivedAmounts[i] = IERC20(_tokens[i]).balanceOf(address(this)) - _balancesBefore[i]; // @> VULN: one token listed twice is credited for the same balance increase on every slot
}
```

There is no check that `_pod` is a pod the protocol deployed. The pod's `config().debondCooldown` is 0, so `withdraw` runs in the same transaction. The fix is to accept only known pods.

## Preconditions

- An honest user has debonded a one-asset pod. The locker holds 100 peas and that lock is not yet withdrawn.
- The caller holds 100 peas and approves a contract that returns `[peas, peas]` from `getAllAssets`, pulls 100 peas in `debond`, and reports a cooldown of 0.

## Attack walkthrough

1. Both slots snapshot the locker balance of 100.
2. `debond` transfers 100 peas from the caller into the locker. The balance is 200.
3. Each slot stores `200 - 100`. The lock is `[100, 100]`.
4. `withdraw` transfers 100 and then 100. The locker balance is 0.
5. The caller started the transaction with 100 and ends with 200.
6. The honest user's withdraw of their own lock reverts. The control locker rejects any pod other than the legitimate one, so the 100 peas stay.

## Diagrams

```mermaid
flowchart TD
    A["Locker already holds 100 peas from an honest debond"] --> B["Caller passes a pod that lists peas twice"]
    B --> C["VULN: both slots record the same 100 increase"]
    C --> D["Lock is 100 and 100 after a 100 transfer"]
    D --> E["Cooldown is 0 so withdraw pays 200"]
    E --> F["Caller is up 100 and the honest lock cannot be paid"]
    B --> G["Control rejects any pod that is not the known one"]
    G --> H["Honest 100 peas stay in the locker"]
```

## Impact

The caller spends 100 peas and receives 200. The 100 peas that belonged to the earlier debond are gone, and that user's withdraw does not pay them.

## Fix

**Reject a pod whose asset list repeats a token.** `debondAndLock` copies the addresses
`getAllAssets()` returns and reverts `NOD` when `_doesAddressArrayHaveDup` finds the same
token twice. Storage layout and the external interface stay the same. This is the fix
Peapods shipped ([commit b78912e](https://github.com/peapodsfinance/contracts/commit/b78912e67cb6a6e99221be33964e59d0429c1d7d)).

```diff
         address[] memory _tokens = new address[](_podTokens.length);
+        address[] memory _tokenChecked = new address[](_podTokens.length);
         uint256[] memory _balancesBefore = new uint256[](_tokens.length);
 
         for (uint256 i = 0; i < _tokens.length; i++) {
             _tokens[i] = _podTokens[i].token;
+            _tokenChecked[i] = _tokens[i];
             _balancesBefore[i] = IERC20(_tokens[i]).balanceOf(address(this));
         }
+        require(!_doesAddressArrayHaveDup(_tokenChecked), "NOD");
         _podContract.debond(_amount, new address[](0), new uint8[](0));
```

```diff
     function lockAmount(uint256 _lockId, uint256 i) external view returns (uint256) {
         return locks[_lockId].amounts[i];
     }
+
+    function _doesAddressArrayHaveDup(address[] memory _ary) internal pure returns (bool _hasDup) {
+        address _current;
+        for (uint256 i = 0; i < _ary.length; i++) {
+            _current = _ary[i];
+            for (uint256 j = 0; j < _ary.length; j++) {
+                if ((j != i) && (_current == _ary[j])) {
+                    _hasDup = true;
+                }
+            }
+        }
+    }
 }
```

**Why it stops the exploit.** The attack needs a pod that returns `[peas, peas]`, so both
slots credit the same 100-pea transfer. With the fix that list is scanned before `debond`.
The helper sees peas in both slots, `debondAndLock` reverts `NOD`, and `run()` reverts with
it. The locker still holds the honest 100 peas, `currentLockId` stays 1, and the honest
lock still withdraws those 100 peas. A one-asset legit pod still locks and pays out.

**Provenance.** The finding recommended not allowing arbitrary pods. Peapods instead
shipped the duplicate-token check in commit b78912e (`require(!_doesAddressArrayHaveDup(...), "NOD")`
plus the helper). The patch applies that change to the PoC locker. The unused `allowedPod`
field is left as it was. The PoC's `PodUnwrapLockerFixed` allowlist control is unchanged.
The write-up's earlier sentence that the fix is to accept only known pods is the audit
recommendation; the shipped code is the duplicate check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input.sol](patch/src/test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input.sol);
[test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_patch.sol](test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_patch.sol)
runs the same `Exploit` against it.

```bash
cd 52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_double_counts_one_deposit` (control, original code) | PASS: profit 100 peas, locker emptied, honest lock unpaid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `NOD`; locker keeps 100 peas; honest withdraw pays 100 |
| `test_patched_honestDebondAndWithdrawStillWork` (functionality) | PASS: legit pod locks 100 peas and withdraw returns 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed locker. "Go to the fix" stops on the duplicate comparison in
`_doesAddressArrayHaveDup`, where both slots are peas.

## How to reproduce

```bash
cd 52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_exp
forge test -vv
```

`test_exploit_double_counts_one_deposit` asserts a profit of 100 and an empty locker. `test_control_unknown_pod_is_rejected` asserts the malicious pod reverts and the honest 100 remains.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input.md
- Sherlock issue 37: https://github.com/sherlock-audit/2025-01-peapods-finance-judging/issues/37
- Locker: https://github.com/sherlock-audit/2025-01-peapods-finance/blob/964a6b30c8b3fab408b289ebb26835932086073f/contracts/contracts/PodUnwrapLocker.sol
