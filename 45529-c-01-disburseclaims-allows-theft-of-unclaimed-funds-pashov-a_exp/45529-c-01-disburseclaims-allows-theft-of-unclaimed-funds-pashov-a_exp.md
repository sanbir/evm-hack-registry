# GammaSwap: disburseClaims pays a new period with the previous period's unclaimed tokens

> **Vulnerability classes:** `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice's unclaimed 1000 GS is paid to period 3. Bob, entitled to 100, receives 300 |
| **Vulnerable contract** | `FundingVault.disburseClaims` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (Bob) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Current-period claimable amount is the whole token balance |

## TL;DR

`disburseClaims` sets `totalClaimable[period]` to the vault's entire token balance. That balance still holds rewards users have not claimed. Period-3 claimants are paid from Alice's period-2 balance. Bob's fair share of the new 500 is 100; he receives 300. Carol receives 1200. Alice's later claim pays 0.

## The vulnerable code

```solidity
totalClaimable[_period] = GammaSwapLibrary.balanceOf(claimToken, address(this)); // @> VULN
_claimable = GSMath.min(GammaSwapLibrary.balanceOf(claimToken, address(this)), _claimable);
GammaSwapLibrary.safeTransfer(claimToken, _to, _claimable);
```

The report's fix passes the new amount in as an argument instead of reading the live balance. `disburseClaimsFixed(500)` pays Bob 100, Carol 400, and still leaves Alice her 1000.

## Root cause

The vault keeps unclaimed rewards in the same token balance as the next period's funding. Booking that whole balance to the new period lets the new period's weights spend the old period's tokens.

## Preconditions

- Period 2 was disbursed for 1000 GS and Alice (weight 1000 of 1000) has not claimed.
- Period 3 is funded with 500 GS. Bob's weight is 100 and Carol's is 400, out of 500.
- The manager calls `disburseClaims` with no separate new-amount argument.

## Attack walkthrough

1. After period 2, the vault holds Alice's 1000. Period 3 adds 500. Balance is 1500.
2. `disburseClaims` stores 1500 as `totalClaimable[3]`.
3. Bob claims `1500 * 100 / 500 = 300`.
4. Carol claims `1500 * 400 / 500 = 1200`. The vault is empty.
5. Alice's period-2 claim is capped by `min(balance, 1000)` and pays 0.

## Diagrams

```mermaid
flowchart TD
    A["Alice is owed 1000 and has not claimed"] --> B["500 new rewards arrive and the balance is 1500"]
    B --> C["disburseClaims stores 1500 as period 3 claimable"]
    C --> D["Bob takes 300 and Carol takes 1200"]
    D --> E["Alice's period 2 claim pays 0"]
```

## Impact

Unclaimed rewards are stolen by the next period's claimants. In this run the stolen amount is Alice's full 1000 GS. Bob's personal take is 300 instead of 100, which is the profit the Playground records.

## Fix

**Book only tokens nobody is owed yet to the current period.** `FundingVault` keeps a running
`totalUnclaimed`: tokens booked to some period and not yet paid out. `disburseClaims()` adds only
`balance - totalUnclaimed` to `totalClaimable[period]`, and `claim()` releases what it pays. The
new `uint256` is appended after the last state variable; the existing layout, the external
interface and `claim()`'s payout formula are unchanged.

```diff
     mapping(address => uint256) public paid;
+    uint256 public totalUnclaimed; // FIX: tokens booked to some period and not yet paid out
 ...
     function disburseClaims() external isManager {
         uint256 _period = currentPeriod;
-        totalClaimable[_period] = GammaSwapLibrary.balanceOf(claimToken, address(this)); // @> VULN: prior periods' unclaimed balance is assigned to this period
-        // FIX: totalClaimable[_period] = newClaimable; // pass only this period's fresh rewards
+        uint256 _newClaimable = GammaSwapLibrary.balanceOf(claimToken, address(this)) - totalUnclaimed; // FIX: only tokens nobody is owed yet
+        totalClaimable[_period] += _newClaimable; // FIX: earlier periods' unclaimed balance stays with them
+        totalUnclaimed += _newClaimable;
     }
 ...
         paid[_to] += _claimable;
+        totalUnclaimed -= GSMath.min(totalUnclaimed, _claimable); // FIX: a payout releases its reservation
     }
```

**Why it stops the exploit.** The attack relies on period 3 being booked at the whole 1500 GS
balance. After the period-2 disbursement `totalUnclaimed` is 1000 (Alice's share), so the
period-3 `disburseClaims()` books `1500 - 1000 = 500`. Bob's 100 of 500 weight is then worth 100,
not 300. `run()` requires the 1500 booking and reverts with `period 3 booked the old funds`:
nobody is paid, the vault keeps all 1500 GS, and Alice can still claim her 1000. Disbursing the
same period again adds only tokens that arrived since (`+=`), so repeated calls do not
double-book.

**Provenance.** Pashov's recommendation is to book only the period's new rewards, passed in as
`disburseClaims(uint256 newClaimable)`. GammaSwap's `v1-vaults` repository (the fix-review commit
`dbfbc9c` named in the [report](https://github.com/pashov/audits/blob/master/team/md/GammaSwap-security-review_2024-12-30.md))
is private, and the report has no per-finding fix status, so the shipped fix could not be
checked. The patch keeps the recommendation's intent but computes the new amount on-chain instead
of trusting a caller-supplied number. That keeps the no-argument interface (the PoC's `Exploit`
and the protocol's `VaultRebalancer` call `disburseClaims()`), and it holds in this PoC's model,
where the manager is the attacker's own contract and could pass 1500 to the parameter version.
The report's sample `disburseClaimsFixed` is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a.sol](patch/src/test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a.sol);
[test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a_patch.sol](test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_period3_takes_alices_unclaimed` (control, original code) | PASS: period 3 booked at 1500; Bob 300, Carol 1200, Alice 0, vault empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `period 3 booked the old funds`; vault keeps 1500, Bob and Carol 0; Alice then claims 1000 |
| `test_patched_disburseBooksOnlyNewRewards` | PASS: the same scenario disbursed honestly: period 3 booked at 500; Bob 100, Carol 400, Alice 1000; vault and `totalUnclaimed` end at 0 |
| `test_patched_repeatDisburseAndNextPeriod` | PASS: a second disburse with no new tokens keeps 1000; 200 late rewards make it 1200 (600 each); the next period gets exactly its new 300 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the line that subtracts the 1000
still owed to period 2, leaving 500 to book to period 3.

## How to reproduce

```bash
cd 45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a.md
- Report: https://github.com/pashov/audits/blob/master/team/md/GammaSwap-security-review_2024-12-30.md
- Blamed line: `FundingVault.disburseClaims` balance assignment, as quoted in that review
