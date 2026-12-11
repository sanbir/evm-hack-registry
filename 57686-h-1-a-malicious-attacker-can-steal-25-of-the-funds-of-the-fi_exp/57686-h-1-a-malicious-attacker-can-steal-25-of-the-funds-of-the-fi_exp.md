# Yearn yBOLD — Steal 25% of first depositor funds via share inflation

> **Vulnerability classes:** arithmetic/rounding · first-deposit · direct-drain · frontrun-exposure

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi_exp.sol](test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker steals ~25% of the first honest deposit |
| **Protocol** | Yearn yBOLD / TokenizedStrategy (yv3 Liquity v2 SP strategy) |
| **Vulnerable code** | `TokenizedStrategy._convertToSharesFromTotals` — no dead-share floor; StrategyFactory seeds no deposit |
| **Bug class** | First-depositor / ERC4626 inflation |
| **Finding** | Sherlock 2025-05-yearn-ybold · #57686 · H-1 · reporter **Obsidian** |
| **Report** | [sherlock-audit/2025-05-yearn-ybold-judging](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.md) |
| **Status** | Valid high; mitigate with dead shares / min first deposit / deposit slippage |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Fresh strategy has `totalSupply = 0` and no burned dead shares.
2. Attacker deposits 1 wei → 1 share, then donates until `totalAssets = 1 + victimDeposit/2`.
3. Victim deposits `1e23`; `convertToShares` floors ≈1.999 → **1 share**.
4. Attacker redeems 1 of 2 shares for half the pool → **~25% of the victim deposit stolen**.

---

## The vulnerable code

```solidity
// Yearn TokenizedStrategy._convertToSharesFromTotals (simplified)
if (supply == 0) return assets;
// @> VULN: pure round-down, no dead-share floor / min first deposit
return assets.mulDiv(supply, totalAssets_, Math.Rounding.Down);
```

Strategy construction does **not** seed an initial deposit, so the empty vault is fully inflatable.

---

## Root cause

Share minting is classic ERC4626 round-down against `totalAssets` with no minimum liquidity. Donating assets (or the finding's deposit/redeem inflation loop) raises PPS so the next depositor's share count floors hard, while their full asset amount is still transferred in.

---

## Preconditions

- Newly deployed strategy (via `StrategyFactory`) with zero supply.
- Attacker can frontrun the first real deposit in the mempool.
- Optional: management sets `profitMaxUnlockTime = 0` so a 1-wei report is instant (not required if the attacker waits for unlock).

---

## Attack walkthrough

1. `deposit(1)` → 1 share.
2. Donate `USER_DEPOSIT/2` and `report()` → PPS ≈ half the pending deposit (terminal state of the finding's inflation loop).
3. Victim `deposit(1e23)` → 1 share (rounded down).
4. Attacker `redeem(1)` → ~7.5e22 assets; net profit ≈ 2.5e22 (**25%** of the deposit).

---

## Diagrams

```mermaid
flowchart TD
    A["Empty strategy totalSupply=0"] --> B["Attacker deposits 1 wei → 1 share"]
    B --> C["Donate USER_DEPOSIT/2 + report"]
    C --> D["1 share claims ~5e22 + 1"]
    D --> E["Victim deposits 1e23"]
    E --> F{"shares = assets * 1 / ta"}
    F --> G["Floors to 1 share"]
    G --> H["Attacker redeems half pool"]
    H --> I["Steals 25% of victim deposit"]
```

---

## Impact

Direct theft of approximately one quarter of the first depositor's funds. Subsequent depositors are safer once supply is non-trivial, but every new strategy deployment is a fresh attack surface.

---

## Taxonomy

- `genome: arithmetic/rounding`, `first-deposit`, `direct-drain`, `frontrun-exposure`
- `severity/high` · `sector/vault` · `sector/yield-aggregator` · `platform/sherlock`

---

## Fix

**Burn 1000 dead shares on the strategy's first deposit.** `deposit()` into an empty strategy
must now mint more than `MIN_DEAD_SHARES` (1000) shares, and 1000 of them are burned: they are
added to `totalSupply` but credited to no account. `convertToShares`, `redeem`, `withdraw` and
`report` are unchanged, and so are the storage layout (the new value is a constant) and the
external interface.

```diff
     uint256 public profitMaxUnlockTime; // 0 = instant unlock (admin can set)
+    uint256 public constant MIN_DEAD_SHARES = 1000; // FIX: shares locked by the first deposit
 
     constructor(MockERC20 _asset) {
         asset = _asset;
-        // No initial deposit / dead shares — empty vault is inflatable
+        // No initial deposit here: the first deposit() locks MIN_DEAD_SHARES instead
     }
     ...
-        // @> VULN: pure round-down conversion, no dead-share floor / min first deposit
+        // Round-down is safe now: the first deposit() locked MIN_DEAD_SHARES in the supply
         return (assets * supply) / ta;
     ...
     function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
         shares = convertToShares(assets);
+        if (totalSupply == 0) {
+            // FIX: the first deposit burns MIN_DEAD_SHARES (counted in totalSupply, held by no
+            // account), the burned seed deposit the audit asks for: the price cannot be inflated
+            require(shares > MIN_DEAD_SHARES, "MIN_FIRST_DEPOSIT");
+            shares -= MIN_DEAD_SHARES;
+            totalSupply = MIN_DEAD_SHARES;
+        }
         require(shares != 0, "ZERO_SHARES");
```

**Why it stops the exploit.** The attack needs the attacker to own the whole supply of an empty
strategy with a single share, so that a donation sets the price of one share to half the victim's
deposit. With the fix the attacker's 1-wei first deposit reverts with `MIN_FIRST_DEPOSIT`, the
whole `run()` is rolled back, and the victim keeps its 1e23 BOLD. A first deposit that does pass
leaves at least 1000 burned shares beside the attacker's: with a 1001-wei first deposit and the
same 5e22 donation, the victim gets 2001 shares instead of 1, the attacker loses 4.995e22 and the
victim's rounding loss is 1.67e19 (0.017%).

**Provenance.** The finding recommends a small initial deposit (>1000 wei) when a strategy is
deployed, with the minted shares burned, or a minimum-shares slippage check on deposit. Yearn
labelled the issue "Sponsor Confirmed" and "Won't Fix" ([Sherlock issue #154](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging/issues/154)),
and [yearn/yBOLD](https://github.com/yearn/yBOLD)'s `StrategyFactory` still makes no seed
deposit, so there is no shipped fix to adopt. This PoC's vault has no factory and is deployed
with no funds, so the patch applies the recommended burned seed inside `deposit()`: the first
depositor pays for 1000 shares nobody can redeem (Uniswap V2's `MINIMUM_LIQUIDITY` pattern).
The dead shares are not parked at `address(0)` because this model's `redeem()` does not check
the caller, so shares held by any address could be redeemed back.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.sol](patch/src/test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.sol);
[test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi_patch.sol](test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_steal25pctFirstDepositor` (control, original code) | PASS: victim floors to 1 share; attacker profit and victim loss ~2.5e22 (25% of 1e23) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MIN_FIRST_DEPOSIT`; victim keeps 1e23 BOLD, no shares minted, attacker profit 0 |
| `test_patched_inflationWithValidFirstDepositLoses` (attack with a 1001-wei first deposit) | PASS: victim gets 2001 shares; attacker loses 4.995e22, victim loses 1.67e19 |
| `test_patched_depositsAndWithdrawalsStillWork` (functionality) | PASS: first deposit gets assets - 1000 shares, second is priced 1:1, profit shared pro rata, `withdraw` and `redeem` pay out |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the `MIN_FIRST_DEPOSIT` check
that refuses the attacker's 1-wei first deposit.

---

## Sources

- [AuditVault finding #57686](https://github.com/Auditware/AuditVault/blob/main/findings/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.md)
- [Sherlock judging issue #154](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging/issues/154)
- Vulnerable source: `sherlock-audit/2025-05-yearn-ybold` → strategy inherits Yearn `TokenizedStrategy` convert/deposit; factory does not seed deposit
- Yearn `tokenized-strategy` `_convertToSharesFromTotals` (`assets.mulDiv(supply, totalAssets_, Down)`)
