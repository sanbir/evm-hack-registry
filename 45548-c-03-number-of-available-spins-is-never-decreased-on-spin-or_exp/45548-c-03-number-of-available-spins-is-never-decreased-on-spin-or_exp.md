# Guanciale: one spin allocation drains 50 PRIZE

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50 PRIZE paid for a single allocated spin |
| **Vulnerable contract** | `WheelOfGuantune.spin` |
| **Attacker EOA** | `0xe9b7c7b41738cca584253874d96767d90789ec30` (the spinner) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | spin pays a prize and never decreases extraSpins |

## TL;DR

`spin` requires `getAvailableSpinsOf(msg.sender) > 0` and then transfers 10 PRIZE. It does not write `extraSpins`. A user who was granted 1 spin calls `spin` five times, receives 50 PRIZE, and `getAvailableSpinsOf` is still 1. The wheel is empty. The control decrements on the first spin, reverts the second, and leaves 40 PRIZE in the wheel.

## Background

Shieldify's December 2024 Guanciale Stake review, finding C-03. `getAvailableSpinsOf` is the allocation the wheel is supposed to consume. The in-scope `spin` path never decreases it, on the spin itself or when the spin is fulfilled. The published test logs the same available count before the spin, after the spin, and after a second spin.

## The vulnerable code

```solidity
function spin() external virtual returns (uint256 available) {
    available = getAvailableSpinsOf(msg.sender);
    require(available > 0, "no spins");
    // @> VULN: the prize is paid and extraSpins is left unchanged, so the same allocation can be spent again
    require(prizeToken.transfer(msg.sender, PRIZE), "prize");
}
```

`getAvailableSpinsOf` returns `extraSpins[user]`. `giveExtraSpins` is the only write.

## Root cause

The check and the state it is supposed to consume are not paired. The transfer is unconditional once the counter is non-zero, and the counter is not updated.

## Preconditions

- The user has been granted one spin.
- The wheel holds at least as many prize tokens as the user will claim. This run funds 50 PRIZE, five prizes of 10.

## Attack walkthrough

1. `giveExtraSpins` sets the user's counter to 1. The wheel holds 50 PRIZE.
2. The first `spin` reads 1, passes the check, and transfers 10 PRIZE.
3. `getAvailableSpinsOf` is still 1.
4. Four more `spin` calls each pass the same check and each pay 10 PRIZE.
5. The user holds 50 PRIZE. The wheel holds 0. The counter is still 1.
6. The control decrements to 0 on the first spin. The second spin reverts with `no spins`.

## Diagrams

```mermaid
flowchart TD
    A["User is granted 1 spin"] --> B["Wheel holds 50 PRIZE"]
    B --> C["VULN spin pays 10 PRIZE and leaves extraSpins at 1"]
    C --> D["Four more spins pass the same check"]
    D --> E["User holds 50 PRIZE and the wheel is empty"]
    B --> F["Control decrements extraSpins"]
    F --> G["Second spin reverts and 40 PRIZE stays in the wheel"]
```

## Impact

One allocated spin pays out the whole prize balance the wheel was funded with. The protocol's spin budget does not constrain the number of prizes. In this run that is 50 PRIZE instead of 10.

## Remediation

Decrement `extraSpins[msg.sender]` inside `spin` before the prize transfer, and do the same when a spin is fulfilled if fulfillment is a separate path.

## Fix

**Consume one spin in spin() before the prize is paid.** `spin` gains one line: after the
`available > 0` check it writes `extraSpins[msg.sender] = available - 1`, then pays the prize. That
is the only change: the storage layout, the interface and the return value (the count read before
the spin) are as before.

```diff
     function spin() external virtual returns (uint256 available) {
         available = getAvailableSpinsOf(msg.sender);
         require(available > 0, "no spins");
-        // @> VULN: the prize is paid and extraSpins is left unchanged, so the same allocation can be spent again
+        extraSpins[msg.sender] = available - 1; // FIX: consume one spin before the prize is paid
         require(prizeToken.transfer(msg.sender, PRIZE), "prize");
     }
```

**Why it stops the exploit.** The attack spends one granted spin five times, because the counter
stays at 1 after each payout. With the fix the first spin takes the counter from 1 to 0 and pays 10
PRIZE. The exploit then reads `getAvailableSpinsOf` as 0, and its own `still == ALLOCATION` check
reverts with `not decreased` before the four extra spins (each of which would fail with `no spins`).
The revert rolls back the run: the wheel keeps all 50 PRIZE and the attacker holds 0. Driving the
steps one at a time, the first spin pays 10 PRIZE and the second reverts with `no spins`, leaving 40
PRIZE in the wheel.

**Provenance.** Shieldify's recommendation for C-03: "Implement a decrease in available spin count
within the code." The team answered "Fixed" against the fixes-review commit `f39543b` of
`GuancialeAI/guan-staking-contracts`, but that repository is not public, so the shipped code could
not be checked. The patch implements the recommendation in this model: decrement the counter that
`getAvailableSpinsOf` reads, inside `spin`, before the payout. The model has no separate
fulfillment path, so that half of the finding's title needs no change here. The PoC's
`WheelOfGuantuneFixed` control is left as is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or.sol](patch/src/test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or.sol);
[test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or_patch.sol](test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_spin_drains_prize_pool` (control, original code) | PASS: one spin pays 50 PRIZE, the wheel holds 0, the counter is still 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `not decreased`; the wheel keeps 50 PRIZE, the attacker 0. Step by step: one spin pays 10 PRIZE, the second reverts with `no spins`, 40 PRIZE stay |
| `test_patched_eachAllocatedSpinPaysOnce` (functionality) | PASS: a user granted 3 spins gets 3 prizes (30 PRIZE) and the fourth spin reverts; a new grant of 1 pays one more prize |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" lands on the prize transfer in `spin`, which in
the patched code runs after the spin has been consumed (the via-IR build gives the storage write on
the line above no step of its own).

## How to reproduce

```bash
cd 45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or_exp
forge test -vv
```

`test_exploit_one_spin_drains_prize_pool` asserts five prizes, a remaining allocation of 1, and an empty wheel. `test_control_second_spin_reverts_after_decrement` asserts one prize and a revert on the second spin. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Guanciale-Stake-Security-Review.md
