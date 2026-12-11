# Devve — settlement pays the claimed amount, not the ETH received

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma_exp.sol](test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.md -->
<!-- date: 2024-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the investor sends **40 ETH** and is credited **10 ETH**. The owner is paid **10 ETH**. **30 ETH** stays in the treasury. The control records and pays the real **40 ETH** |
| **Protocol** | Devve `Treasury.investInProjects` / `settleProjectOwnerFunds` |
| **Vulnerable code** | `msg.value` is not checked against `users.amount`, and settlement transfers `users.amount` |
| **Bug class** | Recorded investment and the ETH actually sent diverge |
| **Finding** | Zokyo — Devve, 30 June 2024 · id 37615 |
| **Report** | [Zokyo Devve, 2024-06-30](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-06-30-Devve.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.md) |
| **Status** | Resolved. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`investInProjects` adds `msg.value` to `investorInvestedAmountPerProjectInETH` and never checks that it equals `users.amount`. `settleProjectOwnerFunds` sets `_amountToWithdraw` to `users.amount` and transfers that.

An investor sends **40 ETH** with `users.amount` of **10 ETH**. The real deposit stored is **40 ETH**. The credit stored is **10 ETH**. Settlement pays the project owner **10 ETH**. The treasury still holds **30 ETH**.

The control requires `msg.value == users.amount` and transfers `investorInvestedAmountPerProjectInETH`. The same **40 ETH** is credited and paid. The treasury ends at **0**.

`run()` does not warp. The 40 ETH is `msg.value` on the single call.

## The vulnerable code

```solidity
function investInProjects(Whitelist memory users) external payable {
    // @> VULN: msg.value is not required to equal users.amount
    investorInvestedAmountPerProjectInETH[users.projectId][msg.sender] += msg.value;
    creditedAmount[users.projectId][msg.sender] = users.amount;
}

function settleProjectOwnerFunds(Whitelist memory users) external {
    uint256 _amountToWithdraw = users.amount;
    // @> VULN: pays users.amount, not investorInvestedAmountPerProjectInETH
    payable(users.userAddress).transfer(_amountToWithdraw);
}
```

The fee check uses `projectTotalCollectedInETH`, which was increased by the real 40 ETH, so a 10 ETH withdrawal passes. The comment on the transfer in the report says that value should be the invested ETH.

## Root cause

Two fields describe one investment and nothing forces them to be equal. The balance mapping follows the ETH that arrived. The payout follows the amount in the calldata. Settlement then moves the calldata amount.

## Preconditions

- `users.amount` is 10 ETH. `msg.value` is 40 ETH. `platformFee` is 0, so the fee does not hide the gap.
- The owner address is the `userAddress` on the whitelist passed to settlement.
- Settlement runs once.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. The investor calls `investInProjects` with 40 ETH and `amount` 10 ETH.
2. `investorInvestedAmountPerProjectInETH` becomes **40 ETH**. `creditedAmount` becomes **10 ETH**.
3. `settleProjectOwnerFunds` sets `_amountToWithdraw` to **10 ETH** and transfers it to the owner.
4. The owner holds **10 ETH**. The treasury holds **30 ETH**.

Control: `amount` is 40 ETH and `msg.value` is 40 ETH. The credit is **40 ETH**. Settlement transfers the invested balance, **40 ETH**. The treasury holds **0**.

## Diagrams

```mermaid
flowchart TD
  A["Investor sends 40 ETH and sets amount to 10 ETH"] --> B["Nothing checks that the two amounts match"]
  B --> C["Real deposit stored is 40 ETH"]
  C --> D["Credit stored is 10 ETH"]
  D --> E["Settlement transfers 10 ETH to the owner"]
  E --> F["30 ETH stays in the treasury"]
  F --> G["A matched call pays the owner the real 40 ETH"]
```

## Impact

The investor paid **40 ETH** and is credited **10 ETH**. The owner is paid **10 ETH** instead of **40 ETH**. **30 ETH** remains in the treasury.

## Remediation

Require `msg.value == users.amount` in `investInProjects`. In `settleProjectOwnerFunds`, transfer `investorInvestedAmountPerProjectInETH` for that investor, not `users.amount`.

## Fix

**Require the ETH sent to equal users.amount and settle the recorded investment.** Two lines of
`Treasury` change, plus the comment on the transfer: `investInProjects` requires
`msg.value == users.amount` before it records anything, and `settleProjectOwnerFunds` sets
`_amountToWithdraw` to the recorded `investorInvestedAmountPerProjectInETH` instead of the calldata
`users.amount`. The storage layout and the external interface are unchanged.

```diff
     function investInProjects(Whitelist memory users) external payable virtual {
-        // @> VULN: msg.value is not required to equal users.amount
+        require(msg.value == users.amount, "amount"); // FIX: the ETH sent must equal the recorded amount
         investorInvestedAmountPerProjectInETH[users.projectId][msg.sender] += msg.value;
         creditedAmount[users.projectId][msg.sender] = users.amount;
         projectTotalCollectedInETH[users.projectId] += msg.value;
@@
     function settleProjectOwnerFunds(Whitelist memory users) external virtual {
         require(!settled, "settled");
-        uint256 _amountToWithdraw = users.amount;
+        uint256 _amountToWithdraw = investorInvestedAmountPerProjectInETH[users.projectId][lastInvestor]; // FIX: pay the recorded ETH
         fundsWithdrawn[users.projectId][users.inETH] += _amountToWithdraw;
         uint256 collected = projectTotalCollectedInETH[users.projectId];
         uint256 deducedAmount = collected - (collected * users.platformFee) / 100;
         require(deducedAmount >= fundsWithdrawn[users.projectId][users.inETH], "check deducedAmount");
-        // @> VULN: pays users.amount, not investorInvestedAmountPerProjectInETH
+        // FIX: pays investorInvestedAmountPerProjectInETH, not users.amount
         payable(users.userAddress).transfer(_amountToWithdraw);
```

**Why it stops the exploit.** The attack needs `investInProjects` to accept 40 ETH against a
`users.amount` of 10 ETH. With the fix that call reverts with `amount` before any deposit or credit
is written; the revert unwinds `run()`, so settlement never runs, the owner is paid 0, the treasury
holds 0 and the 40 ETH goes back to the caller. Independently, settlement now pays the recorded
investment: a matched 40 ETH investment settled with a call that claims `users.amount` of 10 ETH
still pays the owner the recorded 40 ETH.

**Provenance.** Zokyo's recommendation for this finding: validate `msg.value == users.amount` in
`investInProjects`, and base the settlement transfer on `investorInvestedAmountPerProjectInETH`.
The report marks the finding Resolved but links no fix commit, and Devve's Treasury source is not
public, so the patch implements the recommendation. The synthetic Treasury tracks one investor per
project in `lastInvestor` (the PoC's `TreasuryFixed` control settles the same way), so settlement
reads `investorInvestedAmountPerProjectInETH[users.projectId][lastInvestor]`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.sol](patch/src/test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.sol);
[test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma_patch.sol](test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_owner_is_paid_the_credited_amount_not_the_eth_sent` (control, original code) | PASS: 40 ETH invested, 10 ETH credited, owner paid 10 ETH, 30 ETH stuck in the treasury |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `amount`; owner paid 0, treasury holds 0, no deposit or credit recorded, the caller keeps its 50 ETH |
| `test_patched_matchedInvestmentIsSettledInFull` (functionality) | PASS: 40 ETH invested with `amount` 40 is credited 40 and settled 40; treasury ends at 0 |
| `test_patched_settlementUsesRecordedAmount` (functionality) | PASS: under-paying (10 ETH for 40) reverts with `amount`; settlement claiming 10 ETH pays the recorded 40 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Treasury. "Go to the fix" stops on the new `require` in
`investInProjects` that rejects 40 ETH against a 10 ETH claim.

## Sources

- [AuditVault finding 37615](https://github.com/Auditware/AuditVault/blob/main/findings/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.md)
- [Zokyo, Devve, 30 June 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-06-30-Devve.md)

### Taxonomy

- `severity/high`
- `vuln/logic/missing-check`
- `vuln/logic/state-update`
