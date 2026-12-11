# Pheasant: reentrancy lets a relayer pull 90 from a 100 bond

> **Vulnerability classes:** vuln/reentrancy/single-function

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond.md -->
<!-- date: 2024-06 -->


`finalizeWithdrawalBond` transfers the requested amount `A` before clearing `withdrawalAmount` or reducing `totalLocked`. The bond token callbacks into the relayer. The relayer bonded 30 and another relayer bonded 70, so `totalLocked` is 100 and `A` is 30. Each re-entry pulls another 30 while the request is still open. Three pulls succeed. 10 remains, which is `100 % 30`. The relayer receives 90, of which 60 belonged to the other relayer.

```solidity
uint256 A = withdrawalAmount[msg.sender];
require(token.balanceOf(address(this)) >= A, "short");
token.transfer(msg.sender, A); // @> VULN: callback before the request is cleared
if (totalLocked >= A) totalLocked -= A;
withdrawalAmount[msg.sender] = 0;
```

## Diagrams

```mermaid
flowchart TD
    A["Relayer bonds 30 and another relayer bonds 70"] --> B["Relayer requests a withdrawal of 30"]
    B --> C["finalize transfers 30 before clearing the request"]
    C --> D["Token callback re-enters finalize"]
    D --> E["Two more pulls of 30 succeed"]
    E --> F["Relayer holds 90 and 10 remains in the bond"]
```

## Impact

The relayer receives 90 tokens. The bond contract keeps 10. `totalLocked` ends at 10, so the other relayer's 70 is no longer backed. The fixed function clears the request and decreases the bond before the transfer, and the callback's second entry reverts. The relayer receives 30 and 70 stays in the contract.

## Fix

**Make finalizeWithdrawalBond non-reentrant and settle the bond before the transfer.** The
function now takes a `nonReentrant` lock, and clears `withdrawalAmount`, reduces `totalLocked` and
debits the relayer's `bondOf` before `token.transfer`. The lock is a new `bool` declared after the
existing state variables, so the storage layout and the external interface are unchanged.

```diff
-    function finalizeWithdrawalBond() external {
+    function finalizeWithdrawalBond() external nonReentrant {
         uint256 A = withdrawalAmount[msg.sender];
         require(A > 0, "none");
         require(token.balanceOf(address(this)) >= A, "short");
-        // @> VULN:
-        token.transfer(msg.sender, A);
-        if (totalLocked >= A) totalLocked -= A;
-        withdrawalAmount[msg.sender] = 0;
+        withdrawalAmount[msg.sender] = 0; // FIX: effects first: clear the request,
+        if (totalLocked >= A) totalLocked -= A; // reduce totalLocked
+        bondOf[msg.sender] -= A; // and debit the relayer's bond,
+        token.transfer(msg.sender, A); // then make the token call
     }
+
+    // FIX: reentrancy lock, declared after the existing state variables (new slot at the end)
+    bool private locked;
+
+    modifier nonReentrant() {
+        require(!locked, "reentrant");
+        locked = true;
+        _;
+        locked = false;
+    }
```

**Why it stops the exploit.** The attack re-enters `finalizeWithdrawalBond` from the token
callback while the first call is still inside `token.transfer`. With the fix that re-entry
reverts with `reentrant`, and even without the lock it would read a cleared request and revert
with `none`. The relayer receives its 30 once, so `run()`'s check that it pulled 90 reverts with
`pulled` and the whole run rolls back. Replaying the same steps without that check leaves the
relayer with 30, the bond contract with 70 and `totalLocked` at 70.

**Provenance.** Quantstamp recommends a non-reentrant modifier plus Checks-Effects-Interactions,
and its report marks the finding addressed in commit `b0faa8d9`. That commit is not in any public
repository we could find. An unofficial upload of Pheasant Network's contracts
([hosyanwar/contracts, `BondManager.sol`](https://github.com/hosyanwar/contracts/blob/main/contracts/bond-manager/BondManager.sol))
debits the bond and deletes the request before the transfer, without a lock. Because that copy is
not official, the patch follows the audit recommendation and implements both parts. The PoC's
`BondManager` never debited the relayer's own `bondOf` on finalize. The real contract debits its
bond in this function, and so does the PoC's `BondManagerFixed`, so the effects step here does it
too. Without that debit a relayer could repeat the honest request-and-finalize flow and reach the
other relayer's 70.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond.sol](patch/src/test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond.sol);
[test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond_patch.sol](test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pulls_90_of_100` (control, original code) | PASS: the relayer pulls 90, 10 stays in the bond contract |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `pulled`. Replayed without that check, the relayer gets 30, the bond contract keeps 70, `totalLocked` is 70 and the re-entry fails with `reentrant` |
| `test_patched_honestWithdrawalStillWorks` (functionality) | PASS: an EOA relayer withdraws 20 and then 10; `totalLocked` and the balance end at 70 |
| `test_patched_cannotWithdrawBeyondOwnBond` (functionality) | PASS: after withdrawing its 30, a new request reverts with `bond`; the other relayer's 70 stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `BondManager`. "Go to the fix" stops where `totalLocked` is reduced
before the token transfer.

## PoC

```bash
cd 60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond_exp
forge test -vv
```

