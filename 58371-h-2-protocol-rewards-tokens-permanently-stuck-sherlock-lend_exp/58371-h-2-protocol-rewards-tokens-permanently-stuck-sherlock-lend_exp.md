# LEND: 2.8% of every liquidation stays in the router forever

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/liquidation-logic`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 28 COL of a 1000 COL seizure. The liquidator can redeem 972. The 28 has no owner |
| **Vulnerable contract** | `CoreRouter.liquidateSeizeUpdate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the liquidator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Protocol seize share is accrued and never withdrawn |

## TL;DR

On every liquidation, `CoreRouter` multiplies the seized collateral by `PROTOCOL_SEIZE_SHARE_MANTISSA` (2.8e16) and stores the product in `protocolReward`. The borrower loses the full seize. The liquidator is credited `seize - reward` and can `redeem` that credit. Nothing ever reads `protocolReward` except to add to it. A 1000 COL seizure leaves 28 COL in the router with no claim.

## The vulnerable code

```solidity
uint256 currentReward = mul_(seizeTokens, Exp({mantissa: lendStorage.PROTOCOL_SEIZE_SHARE_MANTISSA()}));
lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward); // @> VULN: 2.8% of seized collateral is added to protocolReward, which no function ever pays out
```

The recommended change is a withdrawal or a reserve sink for `protocolReward`. The audited code has neither. `redeem` only pays `totalInvestment`.

## Root cause

`updateProtocolReward` is the only writer, and it replaces the mapping with a larger value. `CoreRouter.redeem` transfers `collateral` against `totalInvestment`, which was increased by `seizeTokens - currentReward`, not by `currentReward`.

## Preconditions

- A borrower has 1000 COL of `totalInvestment` and the router holds that collateral.
- `PROTOCOL_SEIZE_SHARE_MANTISSA` is 2.8e16.
- The lendtroller returns 1000 seize tokens for the repayment.

## Attack walkthrough

1. The router custodies 1000 COL for the borrower.
2. The liquidator calls `liquidate`. The seize is 1000 COL.
3. 28 COL is added to `protocolReward`. The liquidator is credited 972 COL.
4. The liquidator redeems 972 COL.
5. The router still holds 28 COL. Redeeming that 28 reverts with `Insufficient balance`.

## Diagrams

```mermaid
flowchart TD
    A["Borrower investment is 1000 COL"] --> B["Liquidation seizes all 1000"]
    B --> C["VULN adds 28 COL to protocolReward"]
    C --> D["Liquidator is credited 972 and redeems it"]
    D --> E["28 COL remains in the router"]
    E --> F["A redeem of the 28 COL reverts"]
```

## Impact

The protocol's 2.8% seize share cannot be moved to a treasury, a reserve, or any other spender. On this seizure that is 28 COL. The same fraction of every later liquidation is added to the same stranded balance. Suppliers and the liquidator are paid. The protocol is not.

## Remediation

Add a privileged or governance path that transfers `protocolReward[lToken]` out of the router and sets the mapping back down, or fold the amount into the existing reserve. Do not only increment the mapping.

## Fix

**Pay the protocol's seize share to its reserve during the liquidation.** `CoreRouter` stores a `protocolReserve` (its deployer, i.e. governance), and `liquidateSeizeUpdate` transfers the 2.8% `currentReward` there right after booking it in `protocolReward`. `protocolReward` stays as the running total of the share paid out. Nothing else changes: `LendStorage`, `redeem` and the liquidator's 97.2% credit are as before.

```diff
     Collateral public immutable collateral;
+    address public immutable protocolReserve; // FIX: the protocol's reserve receives its seize share
 
     constructor(LendStorage lendStorage_, Lendtroller lendtroller_, Collateral collateral_) {
         lendStorage = lendStorage_;
         lendtroller = lendtroller_;
         collateral = collateral_;
+        protocolReserve = msg.sender; // FIX: the deployer (governance) is the reserve
     }
     ...
-        lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward); // @> VULN: 2.8% of seized collateral is added to protocolReward, which no function ever pays out
+        lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward); // FIX: now the running total of the share paid out below
+        collateral.transfer(protocolReserve, currentReward); // FIX: pay the 2.8% seize share to the protocol reserve instead of leaving it unowned in the router
```

**Why it stops the exploit.** The liquidation still books 28 COL of the 1000 COL seizure as the protocol's share and credits the liquidator 972. The 28 COL now leaves the router during the same call, so after the liquidator redeems its 972 the router holds 0 COL instead of 28 that nobody can redeem. The PoC's run checks that 28 COL is still stranded, so on the patched code it reverts with `stuck`.

**Provenance.** The fix follows the audit's recommendation to add the share to a reserve (Sherlock issue 184). LEND confirmed the issue (Will Fix), and Sherlock lists the fix commit `tenfinance/Lend-V2@3b9fd73`. That repository is private, so the shipped code could not be checked. Paying the fee to the reserve inside the liquidation is the pattern Aave V3 uses for its liquidation protocol fee. The model has no admin role, so the reserve is the router's deployer. In this PoC the `Exploit` contract deploys the whole protocol, so in the replay the `Exploit` contract is that reserve. The patch test deploys the router from a separate governance address to show the share reaching a reserve that is not the liquidator.

**Verified with Foundry.** Patched source: [patch/src/test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend.sol](patch/src/test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend.sol). Test: [test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_patch.sol](test/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_patch.sol).

```bash
cd 58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_protocol_reward_is_stuck` (control, original code) | PASS: 28 COL left in the router, liquidator holds 972 COL, its credit is 0 |
| `test_control_stuck_reward_cannot_be_redeemed` (control, original code) | PASS: a redeem of the 28 COL reverts with `Insufficient balance` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: the run reverts with `stuck`. Replaying its steps: `protocolReward` is 28 COL, the reserve receives 28 COL, the liquidator redeems 972 COL, the router keeps 0 |
| `test_patched_liquidationPaysReserveAndRedeemsStillWork` (functionality) | PASS: router deployed by governance, 1500 COL position, 1000 seized: governance receives 28, the liquidator redeems 972, the borrower redeems its remaining 500, the router ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed code. "Go to the fix" jumps to the new transfer in `liquidateSeizeUpdate` that sends the 28 COL to the reserve.

## How to reproduce

```bash
cd 58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend_exp
forge test -vv
```

`test_protocol_reward_is_stuck` asserts the 28 COL residual. `test_control_stuck_reward_cannot_be_redeemed` asserts a redeem of that residual reverts. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58371-h-2-protocol-rewards-tokens-permanently-stuck-sherlock-lend.md
- Sherlock issue 184: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/184
- Blamed lines: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L300
- Taxonomy: genome reward-accounting, liquidation-incentives, dos/frozen-funds, loss-of-funds/locked-funds, known-pattern, always, redesign-logic, blast-radius/protocol-wide. Tags severity/high, sector/lending, sector/bridge, sector/governance, platform/sherlock.
