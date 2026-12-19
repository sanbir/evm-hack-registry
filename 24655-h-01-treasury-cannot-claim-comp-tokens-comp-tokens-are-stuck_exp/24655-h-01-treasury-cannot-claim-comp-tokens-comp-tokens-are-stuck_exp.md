# Notional TreasuryAction — COMP harvest keeps only the balance delta

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds · vuln/dependency/unsafe-external-call

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck.md -->
<!-- date: 2022-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Notional |
| **Finding** | Code4rena 2022-01 H-01, AuditVault 24655 |
| **Vulnerable code** | `TreasuryAction.claimCOMPAndTransfer` |
| **Harm** | 1,000 COMP stuck in TreasuryAction; treasury receives 0 |
| **Chain** | local synthetic |

## TL;DR

`claimCOMPAndTransfer` snapshots the COMP balance, calls `Comptroller.claimComp`, and forwards only the increase. `claimComp` is permissionless and pays any holder the caller names. An attacker claims for TreasuryAction first. The manager's later harvest sees a zero delta, transfers nothing, and the COMP stays in TreasuryAction.

## The vulnerable code

```solidity
uint256 balanceBefore = COMP.balanceOf(address(this));
COMPTROLLER.claimComp(address(this), cTokens);
uint256 balanceAfter = COMP.balanceOf(address(this));
// @> VULN: only the delta is forwarded. A prior permissionless claimComp makes this 0.
uint256 amountClaimed = balanceAfter - balanceBefore;
if (amountClaimed != 0) COMP.transfer(treasuryManager, amountClaimed);
```

This is the audited body. The note in the original source even says the snapshot exists so the contract does not transfer COMP it already held. That is exactly the trap: COMP claimed by someone else is COMP the harvest will not transfer.

## Root cause

Compound's `claimComp(address holder, address[] cTokens)` does not check `msg.sender`. Rewards can be pushed onto TreasuryAction at any time. Because the harvest measures a delta instead of the contract's COMP balance, those tokens are invisible to the sweep. Notional's own note says the tokens can only be recovered later by listing cCOMP and using a different reserve path, which is an upgrade, not a harvest.

## Preconditions

TreasuryAction has accrued COMP sitting in the comptroller. Anyone can call `claimComp`. The manager then calls the harvest as usual.

## Attack walkthrough

1. The comptroller holds 1,000 COMP owed to TreasuryAction.
2. The attacker calls `claimComp(TreasuryAction)`. The 1,000 COMP moves onto TreasuryAction.
3. The manager calls `claimCOMPAndTransfer`.
4. `amountClaimed` is `balanceAfter - balanceBefore` = 0. The treasury transfer is skipped.
5. TreasuryAction still holds 1,000 COMP. The treasury holds 0.

The control forwards `balanceOf(this)` instead of the delta. After the same pre-claim, the treasury receives the full 1,000 COMP.

## Diagrams

```mermaid
flowchart TD
    A["Comptroller holds 1000 COMP for TreasuryAction"] --> B["Attacker calls claimComp for TreasuryAction"]
    B --> C["1000 COMP now sits on TreasuryAction"]
    C --> D["Manager calls claimCOMPAndTransfer"]
    D --> E["VULN: delta is 0 so nothing is transferred"]
    E --> F["1000 COMP stuck, treasury balance stays 0"]
```

## Impact

Accrued COMP is no longer deliverable to the treasury by the harvest function. The attacker does not receive the tokens. The protocol does not either, until it upgrades or lists a cCOMP market. That is a freeze of the reward balance.

## Remediation

Transfer the contract's whole COMP balance, not the difference around `claimComp`. The original recommendation is the same.

## Fix

**Transfer the contract's whole COMP balance.** `claimCOMPAndTransfer` still calls `claimComp`, then sets `amountClaimed` to `COMP.balanceOf(address(this))` and transfers that amount to `treasuryManager`. The storage layout and the function signature stay as they are. The recipient stays `treasuryManager`: in Notional V2.1, `msg.sender` is the treasury manager because of `onlyManagerContract`, and this model has no such check.

```diff
    function claimCOMPAndTransfer(address[] calldata cTokens) external returns (uint256) {
-        uint256 balanceBefore = COMP.balanceOf(address(this));
        COMPTROLLER.claimComp(address(this), cTokens);
-        uint256 balanceAfter = COMP.balanceOf(address(this));
-        // @> VULN: only the delta is forwarded. A prior permissionless claimComp makes this 0.
-        uint256 amountClaimed = balanceAfter - balanceBefore;
+        // FIX: forward the whole COMP balance, including tokens a prior claimComp already paid in.
+        uint256 amountClaimed = COMP.balanceOf(address(this));
        if (amountClaimed != 0) COMP.transfer(treasuryManager, amountClaimed);
        return amountClaimed;
    }
```

**Why it stops the exploit.** The attacker still calls `claimComp` for TreasuryAction, and 1,000 COMP lands on the action before the harvest. The patched harvest reads that whole balance, transfers 1,000 COMP to the treasury, and returns `1000e18`. `run()` requires that return value to be 0, so it reverts with `harvest saw a delta` and the run rolls back. TreasuryAction holds 0 COMP, and the 1,000 COMP is still on the comptroller. Harvesting that same action afterwards returns `1000e18` to the treasury and leaves the action empty.

**Provenance.** This is the fix Notional shipped in V2.1 ([`TreasuryAction.claimCOMPAndTransfer` in d89be9474e](https://github.com/notional-finance/contracts-v2/blob/d89be9474e181b322480830501728ea625e853d0/contracts/external/actions/TreasuryAction.sol#L83-L99)). The commit message names [code-423n4/2022-01-notional-findings#192](https://github.com/code-423n4/2022-01-notional-findings/issues/192). Their body is `claimComp`, then `uint256 bal = COMP.balanceOf(address(this))`, then `COMP.safeTransfer(msg.sender, bal)` when `bal > 0`. This patch keeps `treasuryManager` and `MiniToken.transfer` because `Exploit.run` is the caller here. The same delta is present again in the March 2023 Sherlock snapshot (`sherlock-audit/2023-03-notional`) and on branch `audit/sherlock-audit-fixes` as of `a200877c2b` (18 Jul 2023); that later code is a separate regression, and this patch follows the V2.1 fix for the Code4rena finding. Code4rena's recommendation is the same whole-balance sweep.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck.sol](patch/src/test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck.sol);
[test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck_patch.sol](test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck_patch.sol)
runs the same `Exploit` against it.

```bash
cd 24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_comp_stuck_after_permissionless_claim` (control, original code) | PASS: harvest returns 0, treasury holds 0, TreasuryAction holds 1000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harvest saw a delta`; action holds 0 and the comptroller still has 1000e18; a harvest on that action returns 1000e18 and the treasury receives it |
| `test_patched_harvestForwardsFullBalance` (functionality) | PASS: unclaimed harvest returns 1000e18; a later pre-claim of 250e18 is forwarded; 10e18 already held plus 40e18 newly claimed returns 50e18; treasury ends at 1300e18 and the action holds 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed harvest. "Go to the fix" stops on `amountClaimed = COMP.balanceOf(address(this))`, the line that replaces the delta.

## How to reproduce

```bash
cd 24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck.md
- Code4rena report: https://code4rena.com/reports/2022-01-notional
- Compound `claimComp`: https://github.com/compound-finance/compound-protocol/blob/master/contracts/Comptroller.sol
