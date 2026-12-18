# Fraxlend leveragedPosition leaves the exchange rate stale, so the next mint withdraws 1500 FRAX

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/logic/state-update · vuln/logic/price-calculation
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17912-leveragedposition-and-repayassetwithcollateral-do-not-update.md -->
<!-- date: 2022-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob mints 1000 shares instead of 500 and withdraws 1500 FRAX. Alice is left with 1500 FRAX instead of 2000 |
| **Vulnerable contract** | `FraxlendPair.leveragedPosition` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (Bob) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Stale `exchangeRate` on a debt-increasing call |

## TL;DR

Alice has deposited 1000 FRAX and holds 1000 shares at a stored rate of 1e18. Interest then adds 1000 FRAX, so a fresh rate would be 2e18. `leveragedPosition` books 100 FRAX of debt and checks solvency with the stored rate. It does not call `updateExchangeRate`. Bob deposits 1000 FRAX and is minted 1000 shares instead of 500. After the rate is refreshed to 1.5e18 he withdraws 1500 FRAX. The control calls `updateExchangeRate` first, mints 500 shares, and withdraws 1000 FRAX.

## Background

Trail of Bits reviewed FraxLend in the same April–May 2022 engagement as FPIController (published 3 August 2022). `isSolvent` runs after the function body and reads `exchangeRateInfo.exchangeRate`. `updateExchangeRate` is what refreshes that value, and it returns the stored rate when `lastTimestamp` is already this block. `borrowAsset` calls it. `leveragedPosition` and `repayAssetWithCollateral` do not, so they can borrow against a rate from before the latest accrual. This reduction keeps that split: interest is accrued in `totalAssets`, the stored rate stays 1e18 until someone calls `updateExchangeRate`, and the second user's mint and withdraw both read the stored rate.

## The vulnerable code

```solidity
modifier isSolvent(address borrower) {
    _;
    require(_isSolvent(borrower, exchangeRate), "FraxLendPair: user is insolvent");
}

function leveragedPosition(uint256 borrowAssets) external isSolvent(msg.sender) {
    debt[msg.sender] += borrowAssets;
}
```

`mint` prices shares as `assets * 1e18 / exchangeRate`. `withdraw` prices assets as `shares * exchangeRate / 1e18`.

## Root cause

The rate is a cached value. Accruing interest updates `totalAssets` and not `exchangeRate`. A debt-increasing function that skips `updateExchangeRate` leaves the cache in place for every later mint and withdraw in the same block, and for later blocks until something else refreshes it.

## Preconditions

- Alice already seeded the pair: 1000 FRAX, 1000 shares, rate 1e18. `lastTimestamp` is 0, so one `updateExchangeRate` call in this block will write a new rate. The replay timestamp is 1, so that call is not a no-op.
- Interest of 1000 FRAX is minted into the pair before Bob arrives. No timestamp warp is required.

## Attack walkthrough

1. `accrueInterest(1000 ether)` makes `totalAssets` 2000e18. `fairMint(1000 ether)` is 500e18 shares ([output.txt](output.txt)).
2. Alice's `leveragedPosition(100 ether)` stores the debt. Collateral at the stale rate is 1000e18, so the solvency check passes. The fair collateral is 2000e18.
3. Bob's `mint(1000 ether)` divides by 1e18 and mints 1000e18 shares.
4. `updateExchangeRate` now sees 3000e18 assets and 2000e18 shares and writes 1.5e18.
5. Bob withdraws those 1000 shares for 1500e18 FRAX. His balance goes from 1000e18 to 1500e18, a gain of 500e18. The pair has 1500e18 left for Alice's 1000 shares. At the fair mint she would still have had 2000e18.
6. Control: `updateExchangeRate` before the mint writes 2e18. The mint is 500e18 shares and the withdraw returns 1000e18. Bob's balance is unchanged and the pair still holds 2000e18.

## Diagrams

```mermaid
flowchart TD
    Seed["Alice holds 1000 shares at rate 1e18"] --> Accrue["Interest adds 1000 FRAX"]
    Accrue --> Skip["leveragedPosition books debt and skips the rate update"]
    Skip --> Mint["Bob mints 1000 shares instead of 500"]
    Mint --> Refresh["Rate becomes 1.5e18 only after that mint"]
    Refresh --> Out["Bob withdraws 1500 FRAX"]
    Out --> Fair["An update before the mint yields 500 shares and 1000 FRAX"]
```

## Impact

Bob receives 500 FRAX of Alice's interest. The stale mint is 1000 shares against a fair mint of 500 shares, and the withdrawal is 1500 FRAX against a fair withdrawal of 1000 FRAX. Alice's 1000 shares are backed by 1500 FRAX instead of 2000 FRAX.

## Remediation

Call `updateExchangeRate` at the start of every function that increases debt or that mints or burns shares, including `leveragedPosition` and `repayAssetWithCollateral`.

## Fix

**Refresh the exchange rate at the start of leveragedPosition.** `leveragedPosition` now calls
`updateExchangeRate()` before it books debt, so the debt, the solvency check and every later
mint and withdraw in the block read the fresh rate. That is the only change: the storage layout,
the interface and the other functions are as before. This is the shape of Fraxlend's own code:
the public `FraxlendPairCore`
([pre-deployment version](https://github.com/FraxFinance/fraxlend/blob/6a69b173733c5c4df3fb3e3d4467c176bcec490b/src/contracts/FraxlendPairCore.sol#L1011-L1027))
starts both `leveragedPosition` and `repayAssetWithCollateral` with `_addInterest(); _updateExchangeRate();`.

```diff
     function leveragedPosition(uint256 borrowAssets) external isSolvent(msg.sender) {
-        // @> VULN: debt is increased and solvency reads exchangeRate, but updateExchangeRate is never called
+        updateExchangeRate(); // FIX: refresh the rate before booking debt and checking solvency
         debt[msg.sender] += borrowAssets;
     }
```

**Why it stops the exploit.** The attack needs Alice's borrow to leave the stored rate at 1e18
after interest has doubled `totalAssets`. With the fix her `leveragedPosition(100 ether)` writes
2000e18 / 1000e18 = 2e18 first. Bob's 1000 FRAX then mints 500e18 shares, the same count
`fairMint` predicts, and withdrawing them returns 1000e18 FRAX. The Exploit's check that it got
the stale 1000 shares (`require(staleShares == 1000 ether)`) reverts with `stale mint` and the
whole run is rolled back: Bob keeps exactly his 1000 FRAX and Alice's deposit stays in the pair.
Driven step by step without that check, the patched pair ends with Bob at 1000 FRAX (no profit)
and 2000 FRAX backing Alice's 1000 shares.

**Provenance.** Trail of Bits (TOB-FRAXLEND-5) recommended adding a call to
`updateExchangeRate` in every function that increases a user's debt. The audited `frax-lend`
commit is not public and the report has no fix log. Every public version of `FraxlendPairCore`,
from the first "Publish code" commit of 15 June 2022
([d1365ad](https://github.com/FraxFinance/fraxlend/blob/d1365ad190bbdc48042820943620371cb8fb91eb/src/contracts/FraxlendPairCore.sol#L897-L913))
on, already refreshes the rate at the top of both functions. The patch adds that call to this
reduction's `leveragedPosition`. The reduction accrues interest through its own `accrueInterest()`
and has no `repayAssetWithCollateral`, so the `_addInterest()` half and the second function have
nothing to change here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update.sol](patch/src/test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update.sol);
[test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update_patch.sol](test/17912-leveragedposition-and-repayassetwithcollateral-do-not-update_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_user_mints_and_withdraws_too_much` (control, original code) | PASS: 1000e18 stale shares minted, 1500e18 FRAX withdrawn, 1500e18 left for Alice |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stale mint`; Bob keeps 1000 FRAX, the pair keeps 1000e18 assets and 1000e18 shares |
| `test_patched_leveragedPositionRefreshesRate` (functionality) | PASS: the borrow writes rate 2e18; Bob mints 500e18 shares and withdraws 1000e18; the pair keeps 2000e18 for Alice |
| `test_patched_solvencyUsesFreshRate` (functionality) | PASS: after interest, a 1500 FRAX position against 1000 shares is allowed at the fresh rate; 2100 FRAX reverts as insolvent |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pair. "Go to the fix" stops on the `updateExchangeRate()` call that
now runs at the start of Alice's `leveragedPosition`.

## Sources

- AuditVault finding: [17912-leveragedposition-and-repayassetwithcollateral-do-not-update](https://github.com/Auditware/AuditVault/blob/main/findings/17912-leveragedposition-and-repayassetwithcollateral-do-not-update.md)
- Trail of Bits, Frax Finance Security Assessment, 3 August 2022: https://github.com/trailofbits/publications/blob/master/reviews/FraxQ22022.pdf
- `FraxFinance/fraxlend` `src/contracts/FraxlendPairCore.sol` `leveragedPosition`, `repayAssetWithCollateral`, `updateExchangeRate`, and the `isSolvent` modifier.
