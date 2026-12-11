# Aarna — withdraw pays 400 of a 1000 entitlement

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a_exp.sol](test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the user is entitled to **1000 oToken** and is paid **400**. The **600** shortfall is not sent, and the **1000** shares are still burned |
| **Protocol** | Aarna `AFiBase.withdraw` |
| **Vulnerable code** | else branch transfers `balanceOf(address(this))` instead of reverting |
| **Bug class** | A short balance is paid out and treated as a full redemption |
| **Finding** | Zokyo — Aarna, 4 January 2024 · id 37167 |
| **Report** | [Zokyo Aarna report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-04-aarna.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.md) |
| **Status** | Fixed by reverting when the balance cannot cover the entitlement. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`withdraw` computes `redFromContract` from the user's shares and the accounted assets. It then pays the full amount only when the contract's oToken balance is at least that large. Otherwise it transfers whatever balance it has.

The user owns **1000** shares against **1000** of accounted assets, so the fair payout is **1000**. The contract holds **400**. The else branch transfers **400** and the function still burns the **1000** shares. Paid **400**, fair **1000**, short **600**.

`run()` does not warp.

## The vulnerable code

```solidity
uint256 redFromContract = accountedAssets * shares / totalShares;
if (oToken.balanceOf(address(this)) >= redFromContract) {
    oToken.transfer(msg.sender, redFromContract);
} else {
    // @> VULN: balance is below the entitlement, and the shortfall is not reverted or recorded
    paid = oToken.balanceOf(address(this));
    oToken.transfer(msg.sender, paid);
}
sharesOf[msg.sender] -= shares;
```

The fixed function `require`s the balance to cover `redFromContract` before transferring. A vault holding **400** reverts and keeps the shares. After another **600** is minted to the vault, the same withdraw pays **1000**.

## Root cause

The entitlement and the token balance are different numbers. The code treats a smaller balance as a successful full redemption instead of leaving the position open or recording what is still owed.

## Preconditions

- Accounted assets are **1000** and the user holds all **1000** shares.
- The contract's oToken balance is **400**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. The user withdraws **1000** shares.
2. `redFromContract` is **1000**. The balance check fails.
3. The else branch sets `paid` to **400** and transfers it.
4. The **1000** shares are burned and accounted assets fall by the full **1000**.
5. The user holds **400**. The gap versus the fair amount is **600**.

Control: the same short vault reverts with `"short"`, the shares stay at **1000**, and the user is paid **0**. After the vault is funded with the missing **600**, `withdraw` pays **1000**.

## Diagrams

```mermaid
flowchart TD
  A["User owns 1000 shares against 1000 accounted assets"] --> B["Vault oToken balance is 400"]
  B --> C["withdraw computes an entitlement of 1000"]
  C --> D["Balance is below 1000 so the else branch runs"]
  D --> E["400 is transferred"]
  E --> F["1000 shares are burned"]
  F --> G["Paid 400 of the fair 1000. Shortfall is 600"]
```

## Impact

The withdrawing user receives **400 oToken** and loses a claim on **1000**. **600** of the entitlement is not paid, and the shares that represented it are gone.

## Remediation

Revert when `balanceOf(address(this))` is below `redFromContract`. Pay the full entitlement only when the tokens are present.

## Fix

**Revert the withdraw when the vault cannot pay the full entitlement.** `withdraw` now
`require`s the vault's oToken balance to cover `redFromContract` and always transfers that full
amount. The else branch that paid out whatever balance was left is removed. Storage layout and the
external interface are unchanged. This is the fix Aarna shipped, as recorded in the
[Zokyo report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-04-aarna.md):
"If the available funds are insufficient, the transaction reverts."

```diff
     function withdraw(uint256 shares) external virtual returns (uint256 paid) {
         uint256 redFromContract = accountedAssets * shares / totalShares;
         lastFair = redFromContract;
-        if (oToken.balanceOf(address(this)) >= redFromContract) {
-            oToken.transfer(msg.sender, redFromContract);
-            paid = redFromContract;
-        } else {
-            // @> VULN: balance is below the entitlement, and the shortfall is not reverted or recorded
-            paid = oToken.balanceOf(address(this));
-            oToken.transfer(msg.sender, paid);
-        }
+        // FIX: revert when the balance cannot cover the entitlement; never pay a partial amount
+        require(oToken.balanceOf(address(this)) >= redFromContract, "insufficient oToken");
+        oToken.transfer(msg.sender, redFromContract);
+        paid = redFromContract;
         lastPaid = paid;
         sharesOf[msg.sender] -= shares;
         totalShares -= shares;
```

**Why it stops the exploit.** The loss comes from the else branch: with **400** oToken against a
**1000** entitlement it paid **400** and then burned all **1000** shares. With the fix the same
withdraw reverts with `insufficient oToken` before any transfer or burn. The user keeps all **1000**
shares and is paid **0** instead of **400** for the burned position, and the vault keeps its **400**
oToken. Once the vault holds enough, the withdraw pays the full pro-rata amount.

**Provenance.** The report marks the finding Resolved with a revert on insufficient funds, but links
no fix commit or fixed source. The `require` is our implementation of that described fix, and the
revert reason is ours. Zokyo's alternative, recording the remaining owed amount for later, is not
what Aarna shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.sol](patch/src/test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.sol);
[test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a_patch.sol](test/37167-potential-asset-under-disbursement-in-withdraw-function-of-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_400_of_the_fair_1000` (control, original code) | PASS: paid 400 of the fair 1000, short 600, all 1000 shares burned |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `insufficient oToken`; the user keeps 1000 shares and holds 0 oToken, the vault keeps 400 |
| `test_patched_withdrawPaysFullEntitlement` (functionality) | PASS: covered withdraws pay exactly 500 and 500 and burn only the redeemed shares; a 100 shortfall reverts and keeps the shares; after a top-up the same withdraw pays the full 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the balance `require` that now reverts.

## Sources

- [AuditVault finding 37167](https://github.com/Auditware/AuditVault/blob/main/findings/37167-potential-asset-under-disbursement-in-withdraw-function-of-a.md)
- [Zokyo Aarna report, 4 January 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-04-aarna.md)

### Taxonomy

- `severity/high`
- `vuln/logic/missing-check`
- `vuln/logic/wrong-condition`
