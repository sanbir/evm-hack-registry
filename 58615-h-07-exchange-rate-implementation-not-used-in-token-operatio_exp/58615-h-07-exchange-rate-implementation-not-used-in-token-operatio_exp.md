# Kinetiq — Exchange rate implementation not used in token operations

> **Vulnerability classes:** vuln/cross-contract-state-consistency · reward-accounting

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio_exp.sol](test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `cross-contract-state-consistency` · `use-reentrancy-guard`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1:1 mint/redeem ignores `getExchangeRatio`; after slash, redeem overpays and drains protocol |
| **Protocol** | Kinetiq — StakingManager |
| **Vulnerable code** | `stake` mints `msg.value` 1:1; withdraw pays 1:1 |
| **Bug class** | Exchange-rate API unused in ops |
| **Finding** | Pashov Audit Group · Kinetiq 2025-02-26 · #58615 · H-07 |
| **Report** | [Kinetiq-security-review_2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `getExchangeRatio` / `kHYPEToHYPE` / `HYPEToKHYPE` implement NAV-based rates.
2. `stake()` still does `kHYPE.mint(msg.sender, msg.value)` (1:1).
3. Withdraw pays 1 HYPE per kHYPE instead of `kHYPEToHYPE`.
4. After 10 HYPE slash on 100 staked, ratio is 0.9 but redeem of 100 kHYPE pays **100** instead of **90**.
5. Protocol loss of 10 HYPE. Fix: mint/burn via conversion helpers.

---

## The vulnerable code

```solidity
kHYPE.mint(msg.sender, msg.value); // @> VULN
// FIX: kHYPE.mint(msg.sender, HYPEToKHYPE(msg.value));
```

---

## Root cause

Accounting views and state transitions diverged. The ratio reflects rewards/slashing, but share mint and redeem paths hardcode 1:1, so NAV changes do not adjust user claims.

## Preconditions

- Exchange rate has moved off 1:1 (slashing or rewards).
- User redeems (or stakes) under the 1:1 path.

## Attack walkthrough

1. Stake 100 HYPE → 100 kHYPE minted.
2. Report slash 10 → ratio 0.9; fair redeem of 100 kHYPE = 90 HYPE.
3. Buggy withdraw pays 100 HYPE → **10 HYPE protocol loss**.

## Diagrams

```mermaid
flowchart TD
    A["stake 100 HYPE"] --> B["mint 100 kHYPE 1:1"]
    B --> C["slash 10 HYPE"]
    C --> D{"getExchangeRatio = 0.9"}
    D --> E["withdraw 100 kHYPE"]
    E --> F["pays 100 HYPE not 90"]
    F --> G["protocol loss 10 HYPE"]
```

## Impact

Protocol and remaining stakers subsidize redeemers after negative PnL (and inverse distortion after rewards). Share supply no longer tracks economic claim on HYPE.

## Fix

**Mint and redeem kHYPE at the exchange ratio instead of 1:1.** `stake()` mints
`HYPEToKHYPE(msg.value)`, priced before the deposit is added to `totalStaked`, and `withdraw()`
pays `kHYPEToHYPE(kAmount)`, priced before the burn. `getExchangeRatio()` returns `1e18` while no
kHYPE exists, so the first stake can be priced instead of hitting the old `No kHYPE supply`
revert. The storage layout and the external interface are unchanged. This is the conversion
Kinetiq shipped ([`StakingManager.sol`](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/StakingManager.sol)
and [`StakingAccountant.sol`](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/StakingAccountant.sol)
in the code published for its April 2025 Code4rena audit).

```diff
         uint256 kHYPESupply = kHYPE.totalSupply();
-        require(kHYPESupply > 0, "No kHYPE supply");
+        if (kHYPESupply == 0) return 1e18; // FIX: 1:1 while no kHYPE exists, so the first stake can be priced
         uint256 totalHYPE = totalStaked + totalRewards - totalClaimed - totalSlashing;
         return (totalHYPE * 1e18) / kHYPESupply;
     }
 
     function stake() external payable {
         require(msg.value > 0, "zero");
+        uint256 kHYPEAmount = HYPEToKHYPE(msg.value); // FIX: convert at the ratio before this deposit is counted
         totalStaked += msg.value;
-        // Source: stake mints 1:1, ignoring HYPEToKHYPE / getExchangeRatio.
-        kHYPE.mint(msg.sender, msg.value); // @> VULN: mint 1:1 — exchange rate not applied (should be HYPEToKHYPE(msg.value))
-        // FIX: kHYPE.mint(msg.sender, HYPEToKHYPE(msg.value));
+        kHYPE.mint(msg.sender, kHYPEAmount); // FIX: mint at the exchange ratio, not 1:1
+        // (HYPEToKHYPE returns msg.value 1:1 only while the ratio is exactly 1e18.)
     }
 
-    /// @dev Instant withdraw for the PoC (models queue+confirm paying 1:1).
+    /// @dev Instant withdraw for the PoC (models queue+confirm).
     function withdraw(uint256 kAmount) external {
         require(kHYPE.balanceOf(msg.sender) >= kAmount, "bal");
-        // Buggy: pays 1:1 HYPE per kHYPE instead of kHYPEToHYPE(kAmount).
-        uint256 hypeOut = kAmount; // @> VULN-PAIR: 1:1 redeem ignores kHYPEToHYPE / getExchangeRatio
-        // FIX: uint256 hypeOut = kHYPEToHYPE(kAmount);
+        // Pays what kAmount of kHYPE is worth at the current exchange ratio.
+        uint256 hypeOut = kHYPEToHYPE(kAmount); // FIX: redeem at the exchange ratio, not 1:1
+        // (Converted before the burn, while the supply still includes kAmount.)
         kHYPE.burn(msg.sender, kAmount);
```

**Why it stops the exploit.** The harm is the redeem after the 10 HYPE slash: the ratio is 0.9,
yet 100 kHYPE paid out 100 HYPE. With the fix the same `withdraw(100 kHYPE)` pays
`kHYPEToHYPE(100e18)` = 90 HYPE, so the slash is borne by the kHYPE holder and the protocol keeps
the 10 HYPE. The run's check that it was paid 1:1 (`require(paidHype == 100 ether)`) reverts with
`paid 1:1` and the whole run is rolled back. The first stake still mints 100 kHYPE for 100 HYPE,
because the ratio is 1.0 while no kHYPE exists.

**Provenance.** Pashov's report lists Kinetiq's fixes-review commit `48cfade`, but the
`kinetiq-research/lst` repository is private. Kinetiq's later public code shows the fix it
shipped: `stake()` mints `stakingAccountant.HYPEToKHYPE(msg.value)`, `queueWithdrawal()` books
`stakingAccountant.kHYPEToHYPE(postFeeKHYPE)`, and `_getExchangeRatio()` returns `1e18` when the
kHYPE supply is zero. The audit's sample code fixes `stake()` only; the overpay in this PoC is in
the redeem, which the shipped code also converts, so the patch does both. Kinetiq moved the
conversion into a separate `StakingAccountant`; the patch keeps the PoC's single `StakingManager`
and, like the shipped accountant, converts before the stake or burn changes the ratio.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.sol](patch/src/test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.sol);
[test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio_patch.sol](test/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_oneToOneIgnoresRatio_overpays` (control, original code) | PASS: ratio 0.9 after the slash, fair redeem 90 HYPE, paid 100 HYPE, 10 HYPE protocol loss |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid 1:1`; replaying the steps, 100 kHYPE redeems for 90 HYPE and the manager keeps the other 30 |
| `test_patched_stakeAndRedeemAtExchangeRatio` (functionality) | PASS: first stake 1:1; after 10 HYPE of rewards (ratio 1.1) 110 HYPE mints 100 kHYPE; both stakers redeem 110 HYPE and the manager ends at 0 |
| `test_patched_stakeAfterSlashIsFair` (functionality) | PASS: after a 10 HYPE slash (ratio 0.9) 90 HYPE mints 100 kHYPE; each staker redeems 90 HYPE and the manager ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed StakingManager. "Go to the fix" stops on the redeem that now pays
`kHYPEToHYPE(100 kHYPE)` = 90 HYPE.

## Sources

- [AuditVault finding #58615](https://github.com/Auditware/AuditVault/blob/main/findings/58615-h-07-exchange-rate-implementation-not-used-in-token-operatio.md)
- [Pashov Kinetiq review 2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)
- Reduced source: [kinetiq-research/lst @ c83aa17](https://github.com/kinetiq-research/lst/tree/c83aa178eb429a7e084bdda402aadafe1a58dcc6) — `StakingManager.stake` mint line
