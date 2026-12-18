# SKALE LockableERC777 — a burn callback delegates tokens and then burns them

> **Vulnerability classes:** vuln/reentrancy/single-function

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add.md -->
<!-- date: 2020-01 -->

## Key info

| | |
|---|---|
| **Protocol** | SKALE Token |
| **Finding** | ConsenSys Diligence, Jan 2020, AuditVault 13843 |
| **Vulnerable code** | `LockableERC777._burn` notifies the holder before it subtracts the balance |
| **Harm** | The victim balance drops by 100e18 after those tokens were delegated |
| **Chain** | local synthetic (audited burn order) |

## TL;DR

`_burn` reads the locked amount, requires the tokens to be unlocked, and only then calls `tokensToSend`. The holder callback runs while the balance is still intact, so the holder can delegate the full amount. The burn continues and subtracts that amount anyway.

Here the victim holds 100e18 and is the ERC777 sender. The unlocked check sees a lock of 0. `tokensToSend` delegates 100e18. The balance write then takes the victim from 100e18 to 0. The delegation record still says 100e18. Those delegated tokens were burned.

The control puts one reentrancy lock on both `burn` and `delegate`. The callback's `delegate` reverts, the burn reverts with it, and the victim balance stays 100e18.

## The vulnerable code

The audited order is the unlocked check, then the holder callback, then the balance update.

```solidity
uint256 locked = _getAndUpdateLockedAmount(from);
if (locked > 0) {
    require(_balances[from] >= locked.add(amount), "Token should be unlocked for burning");
}

_callTokensToSend(operator, from, address(0), amount, data, operatorData);

// Update state variables
_totalSupply = _totalSupply.sub(amount);
this.writeBurnedBalance(from, amount);
```

```solidity
// @> VULN: the balance is reduced after tokensToSend, so tokens delegated in that callback are still burned.
uint256 nextBalance = _balances[from] - amount;
_balances[from] = nextBalance;
```

## Root cause

The lock is observed before the external call and the balance is updated after it. `tokensToSend` is allowed to change `delegated`. Nothing reads that new lock again. The subtraction uses the amount from the original call, so a delegation performed in the callback does not stop the burn.

## Preconditions

The holder is a contract registered as the ERC777 tokens-sender, and its `tokensToSend` delegates the amount being burned. The tokens are unlocked at the start of `burn`, so the require does not fire. No admin key is required. The amount here is 100e18.

## Attack walkthrough

1. The victim is minted 100e18 and registered as its own tokens-sender.
2. The victim calls `burn` for 100e18. Locked is 0, so the unlocked require is skipped.
3. `_callTokensToSend` calls `tokensToSend`.
4. The callback delegates 100e18. The delegation record is 100e18 while the balance is still 100e18.
5. `_burn` subtracts 100e18. The victim balance is 0. The delegation record is still 100e18.
6. On the guarded token the same callback hits `nonReentrant` inside `delegate`. The burn reverts. The victim balance stays 100e18 and delegated stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Victim holds 100e18 and locked is 0"] --> B["burn reads the lock and skips the unlocked require"]
    B --> C["tokensToSend delegates the full 100e18"]
    C --> D["VULN: the balance is subtracted after that callback"]
    D --> E["Victim balance falls by 100e18 while delegated still says 100e18"]
```

## Impact

The victim balance drops by 100e18. Those tokens were delegated inside the burn callback, and the delegation record still accounts for 100e18 after the balance is gone. A burn that the lock was supposed to refuse destroyed delegated tokens.

## Remediation

Do not update balances after an untrusted callback that can lock tokens. Call `tokensToSend` before the unlocked check so a delegation in the callback fails that check, or share a reentrancy lock between `burn` and `delegate` so the callback cannot delegate.

## Fix

**Notify the holder before checking the unlocked amount in burn.** `_burn` now calls
`_callTokensToSend` first and reads the locked amount after it. Only the order of those two
steps changes; storage layout, the external interface and the balance update are untouched.
This is the fix SKALE shipped ([skale-manager#128, commit c30cafc](https://github.com/skalenetwork/skale-manager/pull/128/commits/c30cafc0b72dc79c20391d8fe72a2389eb85cdaf)).

```diff
         require(from != address(0), "ERC777: burn from the zero address");
 
+        _callTokensToSend(operator, from, address(0), amount, data, operatorData); // FIX: notify the holder first
+
         uint256 locked = _getAndUpdateLockedAmount(from);
         if (locked > 0) {
             require(_balances[from] >= locked.add(amount), "Token should be unlocked for burning");
         }
 
-        _callTokensToSend(operator, from, address(0), amount, data, operatorData);
-
         // Update state variables
         _totalSupply = _totalSupply.sub(amount);
         this.writeBurnedBalance(from, amount);
```

**Why it stops the exploit.** The attack delegates the 100e18 inside `tokensToSend`, after the
unlocked check has already read a lock of 0. With the fix the callback runs first, so the check
reads a lock of 100e18 and requires a balance of 200e18 against the victim's 100e18. The burn
reverts with `Token should be unlocked for burning`; the revert also undoes the delegation, so
the victim keeps its 100e18 and nothing stays delegated. Burns of unlocked tokens still go
through, and the holder is still notified.

**Provenance.** ConsenSys Diligence recommended calling `_callTokensToSend` before the
unlocked-amount check, and SKALE's commit does exactly that in `LockableERC777._burn`. The same
commit also moves `nonReentrant` from `transfer`/`transferFrom`/`_send` onto the ERC777 hook
calls; that part concerns the send path, not this burn, and is not adopted here. The PoC's
`SkaleTokenGuarded` control contract (a shared lock on `burn` and `delegate`) is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add.sol](patch/src/test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add.sol);
[test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add_patch.sol](test/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add_patch.sol)
runs the same `Exploit` against it.

```bash
cd 13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_reentry_burns_100e18_of_delegated_tokens` (control, original code) | PASS: victim balance 100e18 → 0 while the delegation record stays 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` and a direct `burnAll()` revert with `Token should be unlocked for burning`; the victim keeps 100e18, delegated stays 0 |
| `test_patched_burnsUnlockedTokensAndRespectsLock` (functionality) | PASS: an honest holder burns 40e18, then the 30e18 unlocked part with 30e18 delegated; burning 1 more wei reverts; `tokensToSend` still called on each burn |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the unlocked check, which now runs
after the callback and reverts.

## How to reproduce

```bash
cd 13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add_exp
forge test -vv
```

`test_reentry_burns_100e18_of_delegated_tokens` asserts the victim balance falls by 100e18 and the delegation record stays 100e18. `test_control_guard_blocks_reentry_and_keeps_100e18` asserts the guarded burn reverts and the balance stays 100e18.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/13843-users-can-burn-delegated-tokens-using-re-entrancy-attack-add.md
- ConsenSys Diligence report: https://consensys.net/diligence/audits/2020/01/skale-token/
- Audited burn order: https://consensys.net/diligence/audits/2020/01/skale-token/
- Fix: https://github.com/skalenetwork/skale-manager/pull/128
