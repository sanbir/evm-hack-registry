# FairSide — anyone can inflate FSDVesting and claim the balance

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken.md -->
<!-- date: 2021-11 -->

## Key info

| | |
|---|---|
| **Protocol** | FairSide |
| **Finding** | Code4rena, November 2021, AuditVault 42324 |
| **Vulnerable code** | `FSDVesting.updateVestedTokens` |
| **Harm** | The cliff pays 100 instead of 5. The vesting contract is emptied. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`updateVestedTokens(address _user, uint256 _amount)` checks `_user == beneficiary`. `_user` is chosen by the caller, and the caller is not required to be the FSD token. A stranger passes the beneficiary and 1900.

The schedule unlocks 5 percent at the cliff and the rest linearly over 18 months. On an amount of 100 the cliff pays 5. After the amount is 2000, 5 percent is 100, which is every token the contract holds. The claim transfers 100. The fair claim left 95 locked.

## The vulnerable code

```solidity
require(_user == beneficiary, "FSDVesting::updateVestedTokens: Only beneficiary can update the vested amount");
require(_amount != 0, "FSDVesting::updateVestedTokens: Amount cannot be zero");
// @> VULN: no onlyFsd, and _user is an argument, so any caller can inflate amount.
amount = amount + _amount;
```

The fix is the `onlyFsd` gate. A call from anyone else reverts and does not change `amount`.

## Root cause

The beneficiary check does not bind `msg.sender`. Each user has their own vesting contract, and the intended writer is `FSD`. Without that restriction the stored `amount` can be raised above the tokens actually deposited, and the cliff percentage then covers the whole balance.

## Preconditions

The contract was created with `amount` 100 and holds 100 tokens. The cliff has passed and the 18 month linear period has not meaningfully started, so the linear term is 0. The caller is not FSD. One transaction.

## Attack walkthrough

1. `calculateVestingClaim` is 5.
2. The transaction sender is not the beneficiary.
3. A stranger calls `updateVestedTokens(beneficiary, 1900)`. `amount` becomes 2000.
4. `claimVestedTokens` pays 100, the token balance.
5. The beneficiary holds 100. The vesting contract holds 0.
6. `updateGuarded` from that same non-FSD caller reverts.

Control, with no update, claims 5 and leaves 95 in the contract.

## Diagrams

```mermaid
flowchart TD
    A["Vesting holds 100 and the cliff pays 5"] --> B["Stranger calls updateVestedTokens"]
    B --> C["VULN: amount becomes 2000"]
    C --> D["Five percent of 2000 is 100"]
    D --> E["Claim transfers the whole balance"]
    E --> F["Fair claim would have left 95 locked"]
```

## Impact

95 tokens that should still be vesting are withdrawn at the cliff. The contract that was supposed to hold them is empty.

## Remediation

Restrict `updateVestedTokens` to the FSD token, and stop taking the beneficiary as a caller-supplied argument.

## Fix

**Restrict updateVestedTokens to the FSD token.** `updateVestedTokens` now requires
`msg.sender == fsd` before it changes `amount`. A stranger who passes the beneficiary as
`_user` reverts, so `amount` stays 100 and the cliff claim stays 5. Nothing else changes:
the `_user` argument, the storage layout and the rest of the interface stay as they were.
This is the restriction Code4rena H-01 recommended
([report](https://code4rena.com/reports/2021-11-fairside)).

```diff
     function updateVestedTokens(address _user, uint256 _amount) external {
+        require(msg.sender == fsd, "FSDVesting::updateVestedTokens: Only FSD can update the vested amount");
         require(_user == beneficiary, "FSDVesting::updateVestedTokens: Only beneficiary can update the vested amount");
         require(_amount != 0, "FSDVesting::updateVestedTokens: Amount cannot be zero");
-        // @> VULN: no onlyFsd, and _user is an argument, so any caller can inflate amount.
+        // FIX: only FSD may raise amount; a stranger's call reverts before amount changes.
         amount = amount + _amount;
     }
```

**Why it stops the exploit.** The run still has the stranger call `updateVestedTokens(beneficiary, 1900)`.
The new require compares `msg.sender` to `fsd` (`0xF5D`). The stranger is not FSD, so the
call reverts with `FSDVesting::updateVestedTokens: Only FSD can update the vested amount`.
`amount` stays 100, the vest still holds 100 tokens, the beneficiary holds 0, and
`claimVestedTokens` is never reached. On the original code the same call raised `amount`
to 2000 and the cliff paid 100.

**Provenance.** Code4rena H-01 recommended that only `FSD.sol` may call `updateVestedTokens`,
via an `onlyFSD` role. FairSide confirmed the finding. Duplicate issue 32 showed the same
check as `address(fsd) == msg.sender`. The Code4rena contest repository is no longer
available, and no later `FSDVesting` with a shipped fix was found, so the patch follows
the recommendation. The `_user` argument is kept so the PoC's call still compiles; dropping
it was a separate gas finding (G-14). The Remediation note to stop taking the beneficiary
as an argument is that gas change, not the access-control fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken.sol](patch/src/test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken.sol);
[test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken_patch.sol](test/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stranger_inflates_the_cliff_claim` (control, original code) | PASS: claimed 100, vested amount 2000 |
| `test_control_cliff_pays_5` (control, original code) | PASS: control claim 5 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Only FSD can update the vested amount`; amount stays 100, the vest holds 100, the beneficiary holds 0 |
| `test_patched_fsdUpdateAndCliffClaimStillWork` (functionality) | PASS: a stranger's update reverts; FSD raises amount from 100 to 150; an honest cliff claim still pays 5 and leaves 95 locked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vest. "Go to the fix" stops on the `msg.sender == fsd` check
that now reverts.

## How to reproduce

```bash
cd 42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/42324-h-01-anyone-can-arbitrarily-call-fsdvestingupdatevestedtoken.md
- Code4rena report: https://code4rena.com/reports/2021-11-fairside
- `FSDVesting.updateVestedTokens` as quoted from `code-423n4/2021-11-fairside` `contracts/token/FSDVesting.sol`
