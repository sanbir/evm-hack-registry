# Strata Tranches — donation-prevention gamed → withdrawals stuck

> **Vulnerability classes:** frozen-funds · donation inflation · MIN_SHARES

> **Reproduction:** self-contained Foundry PoC, forge-std only.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/vault` · `platform/cyfrin` · `frozen-funds` · `locked-funds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — all withdrawals revert MinSharesViolation; assets trapped in Strategy |
| **Protocol** | Strata Tranches |
| **Vulnerable code** | `_onAfterWithdrawalChecks` requires `totalSupply >= MIN_SHARES` |
| **Bug class** | Donation inflation under min-share floor |
| **Finding** | Cyfrin · Strata 2025-10-08 · #63224 |

---

## TL;DR

Donate to Strategy before first deposit → first mint is 1 wei of shares. Later large deposits still leave `totalSupply < MIN_SHARES`. Every withdraw reverts; capital stuck.

## The vulnerable code

```solidity
if (totalSupply < MIN_SHARES) revert MinSharesViolation(); // @> VULN
// FIX: seed dead shares / sweep donations before enabling deposits
```

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Strategy
    participant Tranche
    participant Victim
    Attacker->>Strategy: donate 1e18
    Attacker->>Tranche: deposit 1.1e18
    Note over Tranche: mints 1 wei share
    Victim->>Tranche: deposit 1e6
    Note over Tranche: totalSupply still under MIN_SHARES
    Victim->>Tranche: withdraw
    Tranche-->>Victim: MinSharesViolation
```

## Impact

User-deposited assets cannot be withdrawn from Strategy.

## Fix

**Move assets donated before the first deposit into a reserve.** `Tranche` gains one state
variable, `reserve`, appended after the last existing one. When a deposit arrives while
`totalSupply` is 0, everything Strategy already holds is recorded as `reserve`, and
`totalAssets()` returns Strategy's balance minus the reserve. The `MIN_SHARES` check, the share
math and the external interface are unchanged. This is the rule Strata shipped in
`Accounting.calculateNAVSplit`
([commit f344885](https://github.com/Strata-Money/contracts-tranches/commit/f344885d35f2acfd93b80a9c8d37df7e89ae2f08)).

```diff
     Strategy public immutable strategy;
     uint256 public totalSupply;
     mapping(address => uint256) public balanceOf;
+    uint256 public reserve; // FIX: Strategy assets that belong to no share (donations made before the first deposit)
 
     error MinSharesViolation();
 
     function totalAssets() public view returns (uint256) {
-        return strategy.totalAssets();
+        return strategy.totalAssets() - reserve; // FIX: the reserve is not tranche NAV
     }
 
     function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
         uint256 supply = totalSupply;
+        // FIX: no deposits yet, but Strategy reports assets (a donation): move all of it to the reserve
+        if (supply == 0) reserve = strategy.totalAssets();
         uint256 ta = totalAssets();
```

**Why it stops the exploit.** The attack needs the 1e18 donation to set the price of the first
deposit, so that 1.1e18 mints 1 wei of shares. With the fix the donation becomes the reserve,
the tranche's `totalAssets()` is 0, and the 1.1e18 deposit mints 1.1e18 shares (1:1). The run's
own check that it got the 1-wei supply reverts with `1 wei share`. Replaying the same steps by
hand on the patched contracts: Bob's 1,000,000e18 deposit mints 1,000,000e18 shares, `totalSupply`
is far above `MIN_SHARES` (0.1e18), and his 10,000e18 withdrawal goes through.

**Provenance.** Cyfrin recommended a first deposit of at least 1 USDe to `address(1)` when the
Tranche is deployed. Strata fixed it differently: when both tranches have zero NAV and the
Strategy reports assets, `calculateNAVSplit` assigns all of them to the reserve. Cyfrin verified
the fix and noted that the deployer must call `reduceReserve` and make the first deposit in the
same transaction that enables deposits. This PoC's Tranche has no separate accounting contract,
so the patch applies the same rule inside `Tranche`. The patch does not model the seeded first
deposit: a first deposit of a few wei followed by a donation is a different sequence that the
real deployment closes with that seeded deposit, not with this code change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w.sol](patch/src/test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w.sol);
[test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w_patch.sol](test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the 1.1e18 deposit mints 1 wei, 1,000,000e18 more leaves `totalSupply` at 476191 wei, the 10,000e18 withdrawal reverts with `MinSharesViolation` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `1 wei share`; by hand: reserve 1e18, 1.1e18 shares for the first deposit, Bob withdraws 10,000e18, `totalSupply` 990,001.1e18 |
| `test_patched_depositWithdrawAndMinSharesStillWork` (functionality) | PASS: deposits 1:1 with no reserve, partial withdrawals, a donation after the first deposit raises the share price to 2.0 for holders, and a withdrawal that would leave 0.05e18 shares still reverts with `MinSharesViolation` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Tranche. "Go to the fix" stops on the line in `deposit` that moves
the donation to the reserve.

## Sources

- [AuditVault #63224](https://github.com/Auditware/AuditVault/blob/main/findings/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w.md)
- [Cyfrin Strata](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-08-cyfrin-strata-tranches-v2.0.md)
- Fixed: Strata-Money/contracts-tranches@f344885
