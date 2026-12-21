# Cabal: LP unstake burns the shares and still prices them against the pending underlying

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/reward-calculation

> **Reproduction:** cheatcode-free local synthetic of the Move accounting bug. The report's numbers are used: 50 shares unbond 75 tokens. Full trace: [output.txt](output.txt). PoC: [test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under_exp.sol](test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/staking` · `severity/high` · Code4rena Cabal liquid staking, April 2025. The original is Move; this is the same share formula.

## Key info

| | |
|---|---|
| **Protocol** | Cabal liquid staking |
| **Finding** | ret2basic, Code4rena, AuditVault 56895, high |
| **Vulnerable code** | `process_lp_unstake` share pricing |
| **Harm** | 50 shares are paid 75 ULP. 25 ULP is taken from the remaining stake. The vault then holds 25 against 50 shares |
| **Chain** | local synthetic |

## TL;DR

Unstake burns the receipt shares immediately. The underlying tokens stay until the delayed undelegation is paid. The next unstake still multiplies by the full underlying balance. After A deposits 100 and B deposits 50, B's exit leaves 100 shares and 150 underlying, with 50 pending. A's exit of 50 shares computes `50 * 150 / 100 = 75`. The batch pays 75. A's remaining 50 shares have 25 ULP behind them. Subtracting `unstaked_pending_amounts` from the balance makes the same exit pay 50, and 50 ULP remains for the leftover shares.

## The vulnerable code

```solidity
uint256 lp_amount = totalUnderlying;
// @> VULN: lp_amount still includes unstaked_pending_amounts whose shares were already burned
unbonding_amount = shares * lp_amount / (totalShares + shares);
```

## Diagrams

```mermaid
flowchart TD
    A["A stakes 100 and B stakes 50"] --> B["B unstakes 50 shares"]
    B --> C["Shares fall to 100"]
    C --> D["Underlying stays 150 while the 50 is pending"]
    D --> E["A unstakes 50 shares"]
    E --> F["Price is 50 times 150 over 100"]
    F --> G["A is paid 75 and 25 is left for 50 shares"]
```

## Fix

**Subtract pending undelegations before pricing LP shares.** `process_lp_unstake` now sets `lp_amount` to `totalUnderlying - unstaked_pending_amounts`, and `process_lp_stake` divides by the same live underlying. Storage layout and the external interface stay the same. `CabalVaultFixed` in the PoC file is unchanged.

```diff
     function process_lp_stake(uint256 amount) external {
         token.transferFrom(msg.sender, address(this), amount);
-        uint256 shares = totalShares == 0 ? amount : amount * totalShares / totalUnderlying;
+        uint256 shares = totalShares == 0 ? amount : amount * totalShares / (totalUnderlying - unstaked_pending_amounts);
         totalShares += shares;
         totalUnderlying += amount;
         sharesOf[msg.sender] += shares;

     function process_lp_unstake(uint256 shares) external returns (uint256 unbonding_amount) {
         require(sharesOf[msg.sender] >= shares, "shares");
         sharesOf[msg.sender] -= shares;
         totalShares -= shares;
-        uint256 lp_amount = totalUnderlying;
-        // @> VULN: lp_amount still includes unstaked_pending_amounts whose shares were already burned
+        uint256 lp_amount = totalUnderlying - unstaked_pending_amounts;
+        // FIX: exclude pending undelegations whose shares were already burned
         unbonding_amount = shares * lp_amount / (totalShares + shares);
```

**Why it stops the exploit.** After B unstakes 50 shares, `totalShares` is 100, `totalUnderlying` is still 150, and `unstaked_pending_amounts` is 50. A's unstake of 50 shares now prices against 100, so `unbonding_amount` is 50. The batch pays A 50 ULP, the attacker EOA receives that fair 50, and the vault still holds 50 ULP for A's remaining 50 shares.

**Provenance.** Code4rena H-01 recommends subtracting `unstaked_pending_amounts` from `lp_amount` ([report](https://code4rena.com/reports/2025-04-cabal-liquid-staking-token)). The same finding notes that `process_lp_stake` also converts against the inflated balance, so the patch applies the subtraction there as well. The contest repository still shows the original `process_lp_unstake`; no public fix commit was found.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under.sol](patch/src/test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under.sol); [test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under_patch.sol](test/56895-h-01-lp-unstaking-only-burns-the-shares-but-leaves-the-under_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unstake_pays_75_for_50_shares` (control, original code) | PASS: A unbonds 75 for 50 shares; 25 ULP left for the remaining 50 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: A unbonds 50; attacker EOA receives 50; vault holds 50 for the remaining 50 shares |
| `test_patched_stakeAndUnstakeStillWork` (honest stake and unstake) | PASS: 1:1 mint with no pending exit; a later stake while 50 is pending still mints 50; unstake pays 50 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on A's unstake, where `lp_amount` is 150 minus the 50 pending.
