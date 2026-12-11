# BOB Staking — Delegating to address(0) empties contract via alterGovernanceDelegatee

> **Vulnerability classes:** vuln/logic/missing-check · direct-drain · vote-delegation-loop

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern_exp.sol](test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `sector/governance` · `platform/pashov` · `missing` · `direct-drain` · `reward-accounting` · `vote-delegation-loop`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker drains staking-contract balance (rewards / other stakes) |
| **Protocol** | BOB Staking |
| **Vulnerable code** | `BobStaking.alterGovernanceDelegatee` — allows `address(0)` and re-pulls from contract |
| **Bug class** | Missing zero-address reject + wrong "first delegation" branch after undelegate |
| **Finding** | Pashov BOB-Staking security review 2025-10-18 · #63720 |
| **Report** | [Pashov BOB-Staking review](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.md) |
| **Status** | Audit finding — resolved per report (disable `address(0)`). Reproduced as a reduced local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. First non-zero delegation moves the staker's tokens contract → surrogate.
2. Setting delegatee to `address(0)` is allowed; tokens move to a zero surrogate.
3. Re-delegating to a non-zero address sees `governanceDelegatee == 0` and treats it as a **first** delegation.
4. The contract transfers `amountStaked` from its **own** balance (rewards) into the new surrogate — draining the vault. Repeat to empty it.

---

## The vulnerable code

```solidity
function alterGovernanceDelegatee(address newDelegatee) external {
    // FIX: revert if newDelegatee == address(0)
    DelegationSurrogate newSurrogate = _fetchOrDeploySurrogate(newDelegatee);

    if (staker.governanceDelegatee == address(0)) { // @> VULN after prior 0-delegate
        IERC20(stakingToken).safeTransfer(address(newSurrogate), staker.amountStaked);
    } else {
        // move between surrogates
    }
    staker.governanceDelegatee = newDelegatee;
}
```

---

## Root cause

`address(0)` is both the "not yet delegated" sentinel and an allowed target. After a real undelegate-to-zero, the user's tokens sit in the zero surrogate, but the next re-delegate reuses the first-time path that pulls from the main contract.

## Preconditions

- Attacker has non-zero stake.
- At least one whitelisted non-zero delegatee.
- Contract holds extra tokens (rewards or other stakers) ≥ `amountStaked` per cycle.

## Attack walkthrough

1. Deposit 1000e18 rewards; attacker stakes 1e18.
2. Delegate to a whitelisted address (stake leaves contract).
3. Delegate to `address(0)` (tokens → zero surrogate).
4. Delegate again to the non-zero address → pulls 1e18 from rewards into the surrogate.
5. Contract rewards fall from 1000 → 999; repeat to empty.

## Diagrams

```mermaid
flowchart TD
    A["Stake + rewards in contract"] --> B["Delegate to D1"]
    B --> C["Tokens in D1 surrogate"]
    C --> D["Delegate to address 0"]
    D --> E["Tokens in zero surrogate"]
    E --> F["Re-delegate to D1"]
    F --> G["VULN: first-time path pulls from contract"]
    G --> H["Rewards drained into surrogate"]
```

---

## Impact

Any staker can siphon reward inventory (and eventually other users' undelegated stake) by cycling `D → 0 → D`. Full vault empty is possible with enough cycles.

## Fix

**Reject address(0) as a governance delegatee.** `alterGovernanceDelegatee` reverts with
`ZeroDelegatee` when `newDelegatee` is `address(0)`. Nothing else changes: no new state, the same
external interface, and the first-delegation and surrogate-to-surrogate branches are untouched
(only their comments are corrected).

```diff
         if (staker.governanceDelegatee == newDelegatee) revert("DelegateeUnchanged");
         if (staker.amountStaked == 0) revert("ZeroTokenStake");
 
-        // FIX: revert if newDelegatee == address(0); do not treat 0 as undelegated for transfers
+        if (newDelegatee == address(0)) revert("ZeroDelegatee"); // FIX: address(0) stays the "never delegated" sentinel
         DelegationSurrogate newSurrogate = _fetchOrDeploySurrogate(newDelegatee);
 
-        if (staker.governanceDelegatee == address(0)) { // @> VULN: after address(0) delegate, re-pulls amountStaked from contract (rewards)
-            // First time delegation (or after delegating to 0): pull from THIS contract
+        if (staker.governanceDelegatee == address(0)) {
+            // First time delegation: the staker's tokens are still in THIS contract
             stakingToken.transfer(address(newSurrogate), staker.amountStaked);
         } else {
```

**Why it stops the exploit.** The drain needs `governanceDelegatee` to go back to `address(0)`
after a real delegation, so that the next delegation takes the "first time" branch and pays
`amountStaked` out of the contract's own balance a second time. With the guard, `address(0)` only
ever means "never delegated": the attack's first delegation still moves the 1e18 stake to the
`0xD1` surrogate, but the delegate-to-`address(0)` step reverts with `ZeroDelegatee`. The
`Exploit`'s `run()` reverts as a whole, and in a step-by-step replay the staking contract keeps all
1000e18 reward tokens while the `0xD1` surrogate holds only the attacker's own 1e18.

**Provenance.** Pashov's recommendation for H-02 is to disable delegating to `address(0)`. The
report marks the finding Resolved and names fixes commit `44842c6` of `bob-collective/bob-staking`,
but that repository is not public, so the code BOB shipped could not be checked; the patch
implements the recommendation as a guard at the top of the function, in the PoC file's
string-revert style.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.sol](patch/src/test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.sol);
[test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern_patch.sol](test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_delegate_zero_drains_rewards` (control, original code) | PASS: 2e18 leaves the contract, rewards fall from 1000e18 to 999e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ZeroDelegatee`; nothing drained |
| `test_patched_rewardsStayAfterCycleAttempt` (same cycle, step by step) | PASS: zero step reverts, re-delegate reverts `DelegateeUnchanged`; contract keeps 1000e18, surrogate holds only the 1e18 stake |
| `test_patched_delegationSwitchesStillWork` (functionality) | PASS: first delegation, D1 → D2 → D1 switches move the 5e18 stake between surrogates; rewards untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new guard, where the
delegate-to-`address(0)` call reverts.

## Sources

- [AuditVault finding #63720](https://github.com/Auditware/AuditVault/blob/main/findings/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.md)
- [Pashov BOB-Staking security review 2025-10-18](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md)
