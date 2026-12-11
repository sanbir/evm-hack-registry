# Vaultka — a 1-unit deposit resets the victim's unlock

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/governance/timelock-bypass

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo.md -->
<!-- date: 2023-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Vaultka |
| **Finding** | Zokyo, August 2023, AuditVault 44897 |
| **Vulnerable code** | `Water.deposit` writes `userTimelock[receiver]` |
| **Harm** | The victim's 1000 stays in the vault. Withdraw reverts for another 30 days. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`deposit(amount, receiver)` always sets `userTimelock[receiver]` to `block.timestamp + lockTime`. It does not matter that `receiver` already has a deposit whose lock has elapsed.

The victim has 1000 in the vault and the unlock time is the current timestamp, so `withdraw` would succeed. The attacker deposits 1 with `receiver` set to the victim. The unlock moves 30 days forward. The victim's withdraw reverts. The vault still holds 1001, and the victim's wallet is unchanged.

`depositFixed` leaves a non-zero timelock alone. After that deposit the victim withdraws 1000.

## The vulnerable code

```solidity
token.transferFrom(msg.sender, address(this), amount);
assets[receiver] += amount;
// @> VULN: depositing for receiver resets their unlock to now + lockTime.
userTimelock[receiver] = block.timestamp + lockTime;
```

`withdraw` then requires `block.timestamp >= userTimelock[msg.sender]`.

## Root cause

The timelock is per receiver, and every deposit overwrites it with a full `lockTime` measured from now. A deposit made for someone else is enough. Repeating a 1-unit deposit before the new unlock keeps the funds frozen. `lockTime` here is 30 days.

## Preconditions

The victim's earlier deposit has matured: assets are 1000 and `userTimelock` equals the current timestamp. The attacker has 1 unit and approval. One transaction. The maturity is the starting state, not a second warp inside `run`.

## Attack walkthrough

1. The vault holds the victim's 1000. `seedMatured` records assets 1000 and a timelock of `block.timestamp`.
2. That timelock is not in the future, and assets are 1000.
3. The attacker approves 1 and calls `deposit(1, victim)`.
4. `userTimelock` becomes `block.timestamp + 30 days`.
5. The victim's `withdraw(1000)` reverts. Assets are 1001. The victim received 0.

Control calls `depositFixed(1, victim)` on a mature timelock. The timelock stays at `block.timestamp`. `withdraw(1000)` pays the victim 1000.

## Diagrams

```mermaid
flowchart TD
    A["Victim has 1000 and the unlock is now"] --> B["Attacker calls deposit of 1 for the victim"]
    B --> C["VULN: timelock becomes now plus 30 days"]
    C --> D["Victim withdraw reverts"]
    D --> E["1001 stays in the vault"]
    E --> F["A deposit that keeps a mature timelock lets 1000 out"]
```

## Impact

The victim cannot withdraw 1000. Each further 1-unit deposit from anyone resets the same timer, so the freeze lasts as long as the attacker keeps paying the dust.

## Remediation

Stop taking a `receiver` other than the caller, or do not extend a timelock that is already set.

## Fix

**Credit and lock the depositor, not the receiver.** `deposit` adds the amount to
`assets[msg.sender]` and sets `userTimelock[msg.sender]`; the `receiver` argument is no longer
used. This is the fix Vaultka shipped in its Water vault
([SakeV2 `Water.deposit`](https://github.com/Vaultka-Project/SakeV2-public-contracts/blob/main/contracts/Water.sol#L181-L201)).
The signature, the storage layout, `withdraw` and the PoC's `depositFixed` control are unchanged.

```diff
     function deposit(uint256 amount, address receiver) external {
         token.transferFrom(msg.sender, address(this), amount);
-        assets[receiver] += amount;
-        // @> VULN: depositing for receiver resets their unlock to now + lockTime.
-        userTimelock[receiver] = block.timestamp + lockTime;
+        assets[msg.sender] += amount;
+        // FIX: no deposit for others: the caller is credited and only the caller's unlock moves.
+        userTimelock[msg.sender] = block.timestamp + lockTime;
     }
```

**Why it stops the exploit.** The attack needs a deposit made by someone else to rewrite the
victim's timelock. With the fix, `deposit(1, victim)` credits the 1 unit to the attacker and moves
only the attacker's own unlock to now plus 30 days. The victim's timelock stays at the current
timestamp, so `run()`'s check that the lock was reset fails with `lock reset` and the run is
rolled back. Replaying the same calls step by step, the victim withdraws all 1000.

**Provenance.** Zokyo recommended removing the ability to deposit for others. Its report notes
that a first fix attempt let a user deposit to another account and withdraw at once, bypassing the
lockup, and that the final fix (commit `7d32cf5`, not public) left `_receiver` in place with no
function. Vaultka's public SakeV2 `Water.sol` and its verified Arbitrum Water implementations
show that fix: `_deposit(_msgSender(), msg.sender, ...)` and
`userTimelock[msg.sender] = block.timestamp + lockTime`. The patch makes the same change to the
PoC's `Water`. The write-up's second remediation option, not extending a timelock that is already
set (`depositFixed`), was not what Vaultka shipped: it never re-locks after the first deposit, so
later top-ups would skip the lock.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo.sol](patch/src/test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo.sol);
[test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo_patch.sol](test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_deposit_resets_the_mature_lock` (control, original code) | PASS: 1001 assets stuck, victim's timelock reset to 2592001, victim received 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `lock reset`; replayed by hand, the victim's timelock stays at 1, the dust is credited to the attacker, and the victim withdraws 1000 |
| `test_patched_depositLocksAndWithdrawsAfterLock` | PASS: a deposit of 100 is credited to the caller, `withdraw` reverts with `locked` for 30 days, then pays back 100 |
| `test_patched_depositForOtherCannotBypassLock` | PASS: naming another receiver credits the caller, who stays locked; the other account gets nothing and cannot withdraw |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the timelock write, which now moves
the attacker's unlock instead of the victim's.

## How to reproduce

```bash
cd 44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2023-08-30-Vaultka.md
- `Water.sol` `deposit`, as described in that report. `lockTime` and the `userTimelock[receiver] = block.timestamp + lockTime` write are the blamed lines.
