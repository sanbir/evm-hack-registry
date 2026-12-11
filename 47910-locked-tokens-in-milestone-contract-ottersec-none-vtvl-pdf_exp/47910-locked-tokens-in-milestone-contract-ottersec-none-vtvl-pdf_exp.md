# VTVL — `onlyDeposited` locks the remaining milestone allocation

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/dos/lockup · vuln/logic/wrong-condition

> **Reproduction:** self-contained Foundry PoC, no fork and no cheatcodes in the exploit. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.md -->
<!-- date: 2023-04 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — after one recipient withdraws, 100 VTVL is stuck and the other recipient cannot complete or withdraw |
| **Protocol** | VTVL `BaseMilestone` |
| **Vulnerable code** | `onlyDeposited`: `balance >= allocation * recipients.length` |
| **Bug class** | Withdrawals ignored by a constant balance check |
| **Finding** | OtterSec — Robert Chen · #47910 |
| **Report** | [vtvl.io](https://vtvl.io/) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.md) |
| **Compiler** | solc 0.8.27, cancun, via_ir |

## TL;DR

`onlyDeposited` lets a milestone be marked complete only when the contract's token balance is at least `allocation * recipients.length`. That product does not shrink when someone withdraws. With two recipients of 100 each, Alice completes and withdraws 100. The balance is then 100, the check still demands 200, and Bob's `setComplete` reverts. His 100 stays in the contract. Counting `totalWithdrawnAmount` lets Bob complete and withdraw that 100.

## The vulnerable code

```solidity
modifier onlyDeposited() {
    uint256 balance = tokenAddress.balanceOf(address(this));
    // @> VULN: live balance is compared to the original full allocation, which ignores withdrawals
    require(balance >= allocation * recipients.length, "NOT_DEPOSITED");
    // FIX: require(balance + totalWithdrawnAmount >= allocation * recipients.length, "NOT_DEPOSITED");
    _;
}
```

## Root cause

The threshold is a constant computed from the original recipient list. Withdrawals reduce `balanceOf` and do not reduce the threshold. Once any recipient is paid, the remaining balance is below `allocation * recipients.length` even though it still equals the unpaid allocations. `setComplete` is gated by that modifier, and `withdraw` requires complete, so the unpaid tokens cannot move.

## Preconditions

The contract holds exactly the sum of the allocations. At least one recipient completes and withdraws before another recipient is marked complete. No admin action and no time change are required.

## Attack walkthrough

1. Deposit 200 VTVL for Alice and Bob, 100 each (`100000000000000000000` per recipient).
2. `setComplete(Alice)` passes: balance 200 >= 200.
3. Alice withdraws 100. Balance is 100. `totalWithdrawnAmount` is 100.
4. `setComplete(Bob)` hits `onlyDeposited` and reverts `NOT_DEPOSITED` because 100 < 200.
5. The contract still holds 100 VTVL. Bob's balance is 0. Bob is not complete, so he cannot withdraw.

Control: `setCompleteFixed` requires `balance + totalWithdrawnAmount >= allocation * recipients.length`. After the same Alice withdrawal that sum is still 200. Bob completes and withdraws. The contract balance goes to 0 and Bob receives 100.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 200 for two recipients of 100"] --> B["Alice completes while balance is 200"]
    B --> C["Alice withdraws 100 and the balance falls to 100"]
    C --> D["VULN: onlyDeposited still requires balance of at least 200"]
    D --> E["Bob setComplete reverts NOT_DEPOSITED"]
    E --> F["100 VTVL stays in the contract and Bob cannot withdraw"]
```

## Impact

Bob cannot withdraw his 100 VTVL. Those tokens sit in the milestone contract. Depositing another 100 to push the balance back to 200 would itself become stuck under the same check after Bob withdraws, which is the extra loss the report describes. The fixed check releases the original 100 without a top-up.

## Remediation

Do not compare the live balance to the original full allocation. Subtract tokens already withdrawn, or compare the balance minus tokens reserved for still-incomplete milestones with the single milestone's allocation, and track `totalWithdrawnAmount` as the later patch does.

## Fix

**Count tokens already withdrawn when checking that the milestone is fully deposited.**
`onlyDeposited` adds `totalWithdrawnAmount` (which `withdraw()` already maintains) to the live
balance before comparing it with `allocation * recipients.length`. Nothing else changes: no new
state, same storage layout and interface. This is the approach VTVL shipped: per OtterSec's
[VTVL report](https://osec.io/reports/94ef4919-b1c2-4ccf-bfda-24c7ba805505) (OS-VTVL-ADV-05),
commit `cdfa29d` introduced `totalWithdrawnAmount` to track withdrawn tokens and subtracted it
from the locked-token total (`numTokensReservedForVesting`) used by the deposit check.

```diff
     modifier onlyDeposited() {
         uint256 balance = tokenAddress.balanceOf(address(this));
-        // @> VULN: live balance is compared to the original full allocation, which ignores withdrawals
-        require(balance >= allocation * recipients.length, "NOT_DEPOSITED");
-        // FIX: require(balance + totalWithdrawnAmount >= allocation * recipients.length, "NOT_DEPOSITED");
+        // FIX: tokens already withdrawn still count as deposited (VTVL's totalWithdrawnAmount fix)
+        require(totalWithdrawnAmount + balance >= allocation * recipients.length, "NOT_DEPOSITED");
+        // was: require(balance >= allocation * recipients.length), which ignored withdrawals
         _;
     }
```

**Why it stops the exploit.** After Alice withdraws, the milestone holds 100 VTVL and
`totalWithdrawnAmount` is 100. Bob's `setComplete` now sees 100 + 100 = 200, which covers the
200 owed to two recipients, so it passes and Bob can withdraw his 100. In the PoC's `run()` Bob is
no longer locked out, so its `require(bobOpened == false, "bob was not locked")` reverts and the
whole run is rolled back. Replaying the same steps on the patched milestone, Bob completes and
withdraws 100 and the milestone ends with 0 VTVL stuck. A milestone that is not fully funded is
still rejected: 150 deposited for 200 owed reverts `NOT_DEPOSITED`, and so does Bob's completion
if the remaining balance drops to 1 wei below his allocation.

**Provenance.** OtterSec recommended removing the constant and checking
`balance - numTokensReservedForVesting >= milestone.allocation` inside `setComplete`. VTVL instead
fixed it in commit `cdfa29d` by tracking withdrawn tokens in `totalWithdrawnAmount` (the report's
Patch section; the commit itself is not public). The PoC's `BaseMilestone` has no
`numTokensReservedForVesting`, so the shipped fix maps to counting `totalWithdrawnAmount` in
`onlyDeposited`, the check the PoC's `setCompleteFixed` control already uses. The operands are
written `totalWithdrawnAmount + balance` so that via-IR does not merge the patched `setComplete`
with the byte-identical `setCompleteFixed` (which would attribute the check to that function's
lines in the Playground); the sum is the same.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.sol](patch/src/test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.sol);
[test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf_patch.sol](test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_remaining_allocation_cannot_be_withdrawn` (control, original code) | PASS: 100 VTVL stuck in the milestone, Alice paid 100, Bob not complete and paid 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob was not locked`; replaying the steps, Bob completes and receives 100, 0 left in the milestone |
| `test_patched_underfundedMilestoneStillRejected` (guard still works) | PASS: 150 of 200 deposited reverts `NOT_DEPOSITED`; after Alice is paid, 1 wei short for Bob also reverts |
| `test_patched_bothRecipientsPaidInAnyOrder` (functionality) | PASS: Bob then Alice each receive 100 once; the milestone is emptied |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed milestone. "Go to the fix" stops on Bob's `onlyDeposited` check,
which now passes with 100 + 100.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.md
- Report page cited by the finding: https://vtvl.io/
- The quoted `onlyDeposited` modifier and the `totalWithdrawnAmount` fix are taken from that finding. The public page does not publish a month; 2023-04 is the dated OtterSec / VTVL engagement by the named reporter Robert Chen.
