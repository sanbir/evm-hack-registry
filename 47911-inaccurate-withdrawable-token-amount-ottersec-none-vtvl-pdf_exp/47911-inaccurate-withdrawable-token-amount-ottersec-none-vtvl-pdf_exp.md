# VTVL: withdrawAdmin releases 200 when 600 is unreserved

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | VTVL BaseMilestone |
| **Finding** | OtterSec, AuditVault 47911 |
| **Vulnerable code** | `withdrawAdmin` |
| **Harm** | The owner withdraws 200. The fair unreserved amount is 600. 400 stays locked next to the 400 reserved. The corrected withdraw pays 600 and leaves 400 |
| **Chain** | local synthetic |

## TL;DR

`withdrawAdmin` sets `availableAmount` to `allocation * recipients.length - numTokensReservedForVesting`. Allocation is 300 and there are two recipients, so the notional cap is 600. Reserved vesting is 400, so the function transfers 200. The contract's token balance is 1000, and 1000 - 400 = 600 is not reserved. The owner receives 200. 400 of unreserved tokens stays in the contract. The corrected function uses `balanceOf(address(this)) - numTokensReservedForVesting`, transfers 600, and leaves exactly the 400 that is reserved.

## The vulnerable code

```solidity
function withdrawAdmin() public onlyOwner {
    uint256 availableAmount = allocation * recipients.length -
        numTokensReservedForVesting;
    tokenAddress.safeTransfer(msg.sender, availableAmount);
    emit AdminWithdrawn(_msgSender(), availableAmount);
}
```

The fix replaces `allocation * recipients.length` with the contract's token balance.

## Root cause

The notional product `allocation * recipients.length` is not the number of tokens the contract holds, and it is not the number reserved. `numTokensReservedForVesting` is the only figure that tracks tokens actually set aside. Anything the contract holds above `allocation * recipients.length` can never appear in `availableAmount`, so it cannot be withdrawn. Here the balance is 400 above that product. Those 400 are not part of the 400 reserved either. They are stuck.

## Preconditions

The owner calls `withdrawAdmin`. `allocation` is 300. `recipients.length` is 2. `numTokensReservedForVesting` is 400. The contract holds 1000 of the vesting token. No other withdrawal has run.

## Attack walkthrough

1. 1000 is minted to the milestone.
2. `fairWithdrawable` reads `1000 - 400 = 600`.
3. `withdrawAdmin` computes `300 * 2 - 400 = 200`.
4. `safeTransfer` sends 200 to the owner.
5. The contract still holds 800. Of that, 400 is reserved and 400 is the locked surplus.

The control milestone is funded with the same 1000 and the same 400 reserved. Its withdraw uses the balance. The owner receives 600. The contract keeps 400.

## Diagrams

```mermaid
flowchart TD
    A["Balance 1000, reserved 400, allocation 300, two recipients"] --> B["Fair unreserved amount is 1000 minus 400 = 600"]
    B --> C["VULN: availableAmount is 300 times 2 minus 400"]
    C --> D["That product is 200"]
    D --> E["Owner receives 200"]
    E --> F["800 remains: 400 reserved and 400 locked"]
    F --> G["Control pays 600 and leaves the 400 reserved"]
```

## Impact

The owner, who is supposed to be able to recover every token that is not reserved for vesting, is short 400. Those tokens are not assigned to a recipient. They sit in the contract with no withdraw path under this formula. Recipients' 400 reserved tokens are untouched. The loss is the owner's unreserved surplus, not the vested amount.

## Fix

**Withdraw the token balance minus the tokens reserved for vesting.** `withdrawAdmin` computes
`availableAmount` from the vesting token's real balance, `token.balanceOf(address(this))`, instead
of the notional `allocation * recipients.length`. That one line of code is the change; the storage
layout, the interface and the rest of the milestone are as before.

```diff
     function withdrawAdmin() public onlyOwner returns (uint256 availableAmount) {
-        // @> VULN: allocation * recipients.length ignores the real token balance, so surplus above that product stays locked
-        availableAmount = allocation * recipients.length - numTokensReservedForVesting;
-        // FIX: availableAmount = token.balanceOf(address(this)) - numTokensReservedForVesting
+        // FIX: withdrawable = the contract's real token balance minus the tokens reserved for vesting
+        availableAmount = token.balanceOf(address(this)) - numTokensReservedForVesting;
+        // was: allocation * recipients.length - numTokensReservedForVesting (surplus above that product stayed locked)
         token.safeTransfer(msg.sender, availableAmount);
         lastWithdrawn = availableAmount;
         emit AdminWithdrawn(msg.sender, availableAmount);
```

**Why it stops the exploit.** The harm is the short payout: with 1000 in the milestone and 400
reserved, the original formula pays the owner `300 * 2 - 400 = 200` and leaves 400 of unreserved
tokens locked. With the fix `withdrawAdmin` pays `1000 - 400 = 600` and the milestone keeps exactly
the 400 reserved. The run's check that the owner got the short 200 (`require(withdrawn == NOTIONAL - RESERVED)`)
reverts with `withdrawn is not 200` and the whole run is rolled back. Replaying the same state by
hand, the owner receives 600 and the milestone's balance minus its reserved amount is 0.

**Provenance.** OtterSec's remediation for OS-VTVL-ADV-06 in the
[VTVL review](https://osec.io/reports/94ef4919-b1c2-4ccf-bfda-24c7ba805505): compute the amount from
the contract balance minus `numTokensReservedForVesting`. The report says VTVL fixed it in commits
`dbf1f5a` and `cdfa29d`, which also take withdrawn tokens into account; the VTVL repository is not
public, so that code could not be read. The report's sample calls `balanceOf(address(this))` on the
milestone itself, which is not a token; the patch reads the vesting token's balance instead. This
PoC has no recipient withdrawals, so the withdrawn-amount tracking from `cdfa29d` (added for the
related locked-token findings) is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf.sol](patch/src/test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf.sol);
[test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf_patch.sol](test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_ownerWithdrawsLessThanFair` (control, original code) | PASS: owner withdrew 200, fair 600, 400 locked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdrawn is not 200`; on the same state `withdrawAdmin` pays 600 and leaves exactly the 400 reserved |
| `test_patched_withdrawAdminNeverTouchesReserved` (functionality) | PASS: non-owner reverts; 600 then 0 on a second call; a 50 top-up is withdrawn in full; 400 reserved always stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed milestone. "Go to the fix" stops on the line that now subtracts the
reserved tokens from the real balance.

## How to reproduce

```bash
cd 47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf_exp
forge test -vv
```

`run()` does not warp.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf.md
- OtterSec VTVL review (26 July 2023): https://osec.io/reports/94ef4919-b1c2-4ccf-bfda-24c7ba805505
- Protocol: https://vtvl.io/
- Reviewed tree: https://github.com/VTVL-co/vtvl-smart-contracts/tree/audit-ready-jul-23 (patches noted as commits `dbf1f5a` and `cdfa29d`)
