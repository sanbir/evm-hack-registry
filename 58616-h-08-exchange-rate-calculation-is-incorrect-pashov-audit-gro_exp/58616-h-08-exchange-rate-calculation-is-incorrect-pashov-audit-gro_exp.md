# Kinetiq — Exchange rate calculation is incorrect

> **Vulnerability classes:** vuln/reward-accounting · reward-calculation · fix-arithmetic

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro_exp.sol](test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `reward-accounting` · `reward-calculation` · `variant` · `math-is-safe` · `fix-arithmetic`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — multi-manager setup mixes local stake with global PnL → wrong, divergent rates and mispriced redemptions |
| **Protocol** | Kinetiq — StakingManager + ValidatorManager |
| **Vulnerable code** | `getExchangeRatio` local `totalStaked` + global rewards / global supply |
| **Bug class** | Cross-instance accounting inconsistency |
| **Finding** | Pashov Audit Group · Kinetiq 2025-02-26 · #58616 · H-08 |
| **Report** | [Kinetiq-security-review_2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Multiple `StakingManager`s share one `ValidatorManager` (global rewards/slashing) and one kHYPE.
2. Each manager stores **local** `totalStaked` / `totalClaimed`.
3. `getExchangeRatio = (localStaked + globalRewards - localClaimed - globalSlash) / globalSupply`.
4. With SM1=50, SM2=150, rewards=20, supply=200: SM1→0.35, SM2→0.85, **true→1.1**.
5. Redeeming via SM1 shortchanges users (50 kHYPE → 17.5 vs fair 55). Fix: global stake/claim totals.

---

## The vulnerable code

```solidity
uint256 totalHYPE = totalStaked + totalRewards - totalClaimed - totalSlashing; // @> VULN
// totalStaked/totalClaimed LOCAL; rewards/slashing GLOBAL; supply GLOBAL
return (totalHYPE * 1e18) / kHYPESupply;
```

---

## Root cause

PnL is protocol-global but stake/claim counters are per-manager. Dividing a hybrid numerator by global supply yields a rate that is neither the manager's local NAV nor the protocol NAV — and **differs across managers** whenever local stakes differ.

## Preconditions

- ≥2 StakingManagers sharing ValidatorManager + kHYPE.
- Global rewards or slashing non-zero.
- Local stakes unequal (divergence) or even equal (both wrong vs true global).

## Attack walkthrough

1. UserA stakes 50 on SM1; UserB stakes 150 on SM2.
2. ValidatorManager reports 20 rewards.
3. SM1 ratio 0.35e18, SM2 0.85e18, correct 1.1e18.
4. `kHYPEToHYPE(50)` on SM1 = 17.5 vs fair 55 → 37.5 shortfall.

## Diagrams

```mermaid
flowchart LR
    SM1["SM1 local stake 50"] --> R1["ratio 0.35"]
    SM2["SM2 local stake 150"] --> R2["ratio 0.85"]
    VM["VM global rewards 20"] --> R1
    VM --> R2
    True["true NAV 1.1"] -.->|"should be"| R1
    True -.->|"should be"| R2
```

## Impact

Incorrect kHYPE valuation per manager, arbitrage between managers, and systematic under/over-payment on redemptions relative to true protocol NAV. Shared rewards are double-counted or under-attributed depending on local stake share.

## Fix

**Price kHYPE from global stake and claim totals.** Every `StakingManager` now reports its stakes
and claims to one global ledger on the shared `ValidatorManager` (`recordStake` / `recordClaim`),
and `getExchangeRatio` reads the global `totalStaked` / `totalClaimed` from it. The managers still
keep their local counters; `StakingManager`'s storage layout and interface are unchanged, and the
two new `ValidatorManager` variables are appended after its existing ones.

```diff
     function reportReward(uint256 amount) external {
         totalRewards += amount;
     }
+
+    // FIX: global stake/claim ledger shared by every StakingManager (Kinetiq's
+    // StakingAccountant.recordStake/recordClaim). Unrestricted here like
+    // reportReward and kHYPE.mint in this reduction; Kinetiq gates it with
+    // onlyAuthorizedManager.
+    uint256 public totalStaked;
+    uint256 public totalClaimed;
+
+    function recordStake(uint256 amount) external {
+        totalStaked += amount;
+    }
+
+    function recordClaim(uint256 amount) external {
+        totalClaimed += amount;
+    }
 }
 
     function getExchangeRatio() public view returns (uint256) {
         ...
         // Calculate total HYPE: totalStaked + totalRewards - totalClaimed - totalSlashing
-        uint256 totalHYPE = totalStaked + totalRewards - totalClaimed - totalSlashing; // @> VULN: LOCAL totalStaked/totalClaimed mixed with GLOBAL rewards/slashing and GLOBAL kHYPE supply
+        uint256 totalHYPE = validatorManager.totalStaked() + totalRewards - validatorManager.totalClaimed() - totalSlashing; // FIX: GLOBAL stake/claim totals, matching GLOBAL rewards/slashing and GLOBAL kHYPE supply
 
     function stake() external payable {
         require(msg.value > 0, "zero");
         totalStaked += msg.value;
+        validatorManager.recordStake(msg.value); // FIX: report the stake to the global ledger
         kHYPE.mint(msg.sender, msg.value);
 
     function withdraw(uint256 kAmount) external {
         ...
         kHYPE.burn(msg.sender, kAmount);
         totalClaimed += hypeOut;
+        validatorManager.recordClaim(hypeOut); // FIX: report the claim to the global ledger
         (bool ok,) = msg.sender.call{value: hypeOut}("");
```

**Why it stops the exploit.** The harm comes from SM1 pricing kHYPE with its own 50 HYPE of stake
against the global 20 HYPE of rewards and the global 200 kHYPE supply: (50 + 20) / 200 = 0.35. With
the fix SM1 sees the global 200 staked, so (200 + 20) / 200 = 1.1, the same rate SM2 computes. The
run's check that SM1 quotes 0.35 (`require(ratioSM1 == 0.35e18, "sm1 ratio")`) reverts with
`sm1 ratio` and the whole run is rolled back. Rebuilding the same state on the patched contracts,
`kHYPEToHYPE(50 kHYPE)` on SM1 is 55 HYPE (not 17.5), and UserA's redemption through SM1 pays out
the full 55 HYPE.

**Provenance.** Pashov's recommendation: a shared contract tracks global staking totals and the
`StakingManager`s query them. Kinetiq shipped this as a separate `StakingAccountant`: managers call
`recordStake` / `recordClaim` on it, and its `_getExchangeRatio` computes (global `totalStaked` +
rewards - global `totalClaimed` - slashing) / kHYPE supply
([StakingAccountant.sol, as published for the April 2025 Code4rena contest](https://github.com/code-423n4/2025-04-kinetiq/blob/a3913ca2b9d021df45a428e0185ee4f4f45509ae/src/StakingAccountant.sol);
the audited `kinetiq-research/lst` repository and its fixes-review commit are private). The patch
puts the same ledger on the PoC's shared `ValidatorManager`, as the recommendation words it,
because a new contract would change the PoC's deployment order and addresses. Kinetiq restricts
`recordStake` / `recordClaim` to authorized managers (`onlyAuthorizedManager`); this reduction has
no access control anywhere (`kHYPE.mint` and `reportReward` are open too), so the ledger functions
stay open here. A real deployment needs that restriction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.sol](patch/src/test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.sol);
[test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro_patch.sol](test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_localGlobalMix_wrongDivergentRates` (control, original code) | PASS: SM1 0.35, SM2 0.85, true 1.1; 50 kHYPE quoted 17.5 vs fair 55 (37.5 short) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `sm1 ratio`; on the same deposits both managers quote 1.1 and UserA redeems 50 kHYPE through SM1 for 55 HYPE |
| `test_patched_managersShareOneRate` (functionality) | PASS: 100 + 100 staked, 20 rewards: 1.1 on both managers; a 40 kHYPE claim through SM2 pays 44, a 100 kHYPE claim through SM1 pays 110, and the rate stays 1.1 on both |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed managers. "Go to the fix" stops on the exchange-rate line that now reads
the global stake and claim totals.

## Sources

- [AuditVault finding #58616](https://github.com/Auditware/AuditVault/blob/main/findings/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.md)
- [Pashov Kinetiq review 2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)
- Reduced source: [kinetiq-research/lst @ c83aa17](https://github.com/kinetiq-research/lst/tree/c83aa178eb429a7e084bdda402aadafe1a58dcc6) — `StakingManager.getExchangeRatio`
