# H-7: claimAccountRewards pays MORPHO the users rewards

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.md -->
<!-- date: 2025-06 -->

| Field | Value |
|-------|-------|
| Protocol | Notional Exponent |
| Severity | high |
| Source | AuditVault / https://github.com/sherlock-audit/2025-06-notional-exponent-judging |
| Harm | 100 reward tokens stolen to MORPHO address via permissionless claimAccountRewards |

## TL;DR

100 reward tokens stolen to MORPHO address via permissionless claimAccountRewards

## Vulnerable code

See the synthetic reproduction in `test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.sol` — the blamed line is marked `// @> VULN`.

## Root cause

Faithful reduction of the AuditVault finding. The vulnerable line is preserved so the Playground locator points at the real bug, not scaffolding.

## Attack walkthrough

1. Deploy the reduced protocol pieces via the `Exploit` constructor.
2. `run()` performs the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant T as Target
    A->>V: trigger vulnerable path
    V->>V: @> VULN line executes
    V->>T: harm materializes
    A->>A: assert harm
```

## Impact

100 reward tokens stolen to MORPHO address via permissionless claimAccountRewards

## Fix

**Only let an account (or a lending router) claim that account's rewards.** When the caller is
not a lending router, `claimAccountRewards` now requires `msg.sender == account` before it reads
`balanceOf[account]`. Nothing else changes: same storage layout, same external interface, and the
lending-router branch is untouched. This is the fix Notional shipped
([notional-exponent PR #16, "fix: validate account"](https://github.com/notional-finance/notional-exponent/pull/16)).

```diff
         uint256 effectiveSupplyBefore = effectiveSupply();
         if (!ADDRESS_REGISTRY.isLendingRouter(msg.sender)) {
+            require(msg.sender == account); // FIX: only the account itself (or a lending router) can claim its rewards
             // If the caller is not a lending router we get the shares held in a
             // native token account. FIX: require(account == msg.sender) or reject MORPHO.
             sharesHeld = balanceOf[account]; // @> VULN: any account, including MORPHO
```

**Why it stops the exploit.** The attack is a third party calling
`claimAccountRewards(MORPHO, max)`, so that MORPHO's collateral balance of 1000 vault shares is
paid out to MORPHO. The caller is neither a lending router nor MORPHO, so the new check reverts
(no reason string) before any balance is read or any token moves: MORPHO receives 0 RWD and the
vault keeps all 100 RWD in `rewardPool` for the users they belong to. A lending router still claims
on behalf of its users, and a native share holder can still claim for itself.

**Provenance.** The Sherlock finding gave no mitigation; the sponsor linked the fix PR
(`notional-v4/pull/16`, now `notional-finance/notional-exponent`). That PR also changed
`AbstractLendingRouter.claimRewards` to take an `onBehalf` argument behind `isAuthorized`; the
reduced PoC has no lending router contract, so only the `RewardManagerMixin` line is applied.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.sol](patch/src/test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.sol);
[test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary_patch.sol](test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: MORPHO receives all 100 RWD, the user gets none |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts; MORPHO gets 0 RWD, the vault keeps 100 RWD, nothing booked to MORPHO |
| `test_patched_lendingRouterClaimsForUser` (router path) | PASS: a registered router claims for a user, who is paid 100 RWD |
| `test_patched_accountClaimsForItself` (self-claim) | PASS: a stranger's claim for the holder reverts; the holder's own claim pays 100 RWD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `require` that rejects the
claim for MORPHO.

## Taxonomy

- severity/high
- sector/farm
- platform/auditvault

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.md
- Original report: https://github.com/sherlock-audit/2025-06-notional-exponent-judging
- Reduced from: sherlock-audit/2025-06-notional-exponent@82c87105 (RewardManagerMixin.claimAccountRewards)
