# A flat takeFees call zeroes the next management fee

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/dos/griefing`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The fee recipient is minted 0 shares instead of more than 1000 ether |
| **Vulnerable contract** | `FeeVault.takeFees` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Management-fee clock updates with no accrual |

## TL;DR

Anyone can call `takeFees` while the share value is still equal to the high water mark. No shares are minted, but `feesUpdatedAt` becomes the current timestamp. After the vault accrues yield, the management fee for that elapsed second is 0. A second vault that does not get the flat call mints more than 1000 ether of fee shares for the same second.

## Background

Zokyo's December 2024 VaultCraft review. The report shows `fees.feesUpdatedAt = uint64(block.timestamp)` running even when the call minted nothing. Management fee is `managementFee` times assets times the time since `feesUpdatedAt`, divided by a 365.25 day year.

## The vulnerable code

```solidity
feesUpdatedAt = uint64(block.timestamp); // @> VULN: clock moves even when share value did not and no fee was minted
// FIX: if (fee == 0) return; do not write feesUpdatedAt
```

The change that removes the harm:

```diff
- feesUpdatedAt = uint64(block.timestamp);
+ if (fee > 0) feesUpdatedAt = uint64(block.timestamp);
```

## Root cause

The fee formula's only time input is `block.timestamp - feesUpdatedAt`. Writing the timestamp on a zero-fee call deletes the elapsed time. The next call, even after assets increase, multiplies by zero.

## Preconditions

- Both vaults start with assets and supply equal to `31557600 * 1000 ether`, a 100 percent management fee, and `feesUpdatedAt` of 0.
- The block timestamp is 1.
- The griefed vault is called once before the yield and once after. The control vault is called only after the yield.

## Attack walkthrough

1. Flat `takeFees` mints 0 and sets `feesUpdatedAt` to 1.
2. Assets increase by 1 ether.
3. The second `takeFees` computes a zero duration and mints 0.
4. The control vault's single `takeFees` uses a one-second duration and mints more than 1000 ether of shares to the fee recipient.

## Diagrams

```mermaid
flowchart TD
    A["takeFees while share value is flat"] --> B["VULN feesUpdatedAt becomes the current timestamp"]
    B --> C["Yield accrues"]
    C --> D["Next fee multiplies by a zero duration and mints 0"]
    A --> E["Control skips the flat call and mints more than 1000 ether"]
```

## Impact

The fee recipient of the griefed vault receives no shares for that second of assets under management. The control recipient receives more than 1000 ether of shares. A caller can repeat the flat call and keep the management fee at 0.

## Remediation

Write `feesUpdatedAt` only when a nonzero fee was minted, which is the report's recommendation not to update the clock when share value did not increase.

## Fix

**Move the management-fee clock only when a fee was minted.** `takeFees()` now writes
`feesUpdatedAt` only when `fee > 0`. That is the only change: storage layout, the interface and
the fee formula are untouched. This is the fix VaultCraft shipped in its later AsyncVault
deployments ([verified OracleVault 0x4dfF…07d6](https://etherscan.io/address/0x4dfF3ABa0fbd61c332F38205ED4a8Ba42B4407d6#code)):
`if (mgmtFee > 0) fees.feesUpdatedAt = uint64(block.timestamp);`.

```diff
             balanceOf[FEE_RECIPIENT] += shares;
             feeMinted += shares;
         }
-        feesUpdatedAt = uint64(block.timestamp); // @> VULN: clock moves even when share value did not and no fee was minted
-        // FIX: if (fee == 0) return; do not write feesUpdatedAt
+        if (fee > 0) feesUpdatedAt = uint64(block.timestamp); // FIX: the fee clock moves only when a fee was minted
+        // (VaultCraft's shipped AsyncVault: if (mgmtFee > 0) fees.feesUpdatedAt = uint64(block.timestamp);)
     }
 }
```

**Why it stops the exploit.** The attack relies on the flat `takeFees` call moving
`feesUpdatedAt` to the current block while minting nothing. With the fix that call computes a fee
of 0 and leaves the clock at 0, so after the 1 ether of yield the second `takeFees` charges the
full second: 1000.000000031688087814 ether of fee shares, exactly what the control vault mints.
`Exploit.run()` then fails its own check and reverts with `grief still zero`. Time spent with a
flat share value is not lost; it is charged at the next call that mints a fee.

**Provenance.** Zokyo marked the finding Resolved and recommended not updating the timestamp when
the share accrued no value, without linking a commit. VaultCraft's verified sources show the
change: the OracleVault deployed on 2024-11-27
([0x8724…c074](https://etherscan.io/address/0x872418226D8Dbd423084007f33B8e242D5C3c074#code))
still ends `_takeFees` with an unconditional `fees.feesUpdatedAt = uint64(block.timestamp);`,
the one deployed on 2024-12-29 writes it only `if (mgmtFee > 0)`. The PoC's `FeeVault` has a
single fee value, the management fee, so the patch gates the write on `fee > 0`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe.sol](patch/src/test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe.sol);
[test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe_patch.sol](test/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zeroes_management_fee` (control, original code) | PASS: griefed vault mints 0 fee shares, control vault mints more than 1000 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `grief still zero`; replayed step by step, the flat call leaves `feesUpdatedAt` at 0 and the griefed vault mints 1000.000000031688087814 ether, equal to the control |
| `test_patched_feeClockStillAccrues` (fee clock still works) | PASS: a minted fee advances the clock, an immediate repeat charges nothing, and 150 flat seconds are charged at the next mint |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the flat `takeFees` call, where the
clock write is now skipped.

## How to reproduce

```bash
cd 45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe_exp
forge test -vv
```

`test_exploit` is the harm. The control test is the guarded path. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45888-attacker-can-grief-the-management-fee-to-be-lesser-than-expe.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-12-31-VaultCraft.md
