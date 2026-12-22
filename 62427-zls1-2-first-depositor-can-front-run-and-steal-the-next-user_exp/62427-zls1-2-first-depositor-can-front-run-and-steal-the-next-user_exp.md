# Zealous: the first depositor rounds the next stake down to 1 share

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/arithmetic/rounding

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 1,000 ZEAL stake mints 1 share. The attacker redeems 750 and profits 250 ZEAL minus 1 wei |
| **Vulnerable contract** | `ZealPool.stake` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Share mint rounds down after the exchange rate is inflated with rewards |

## TL;DR

stake mints xMint = amount * 1e18 / exchangeRate, rounding down. The attacker stakes 1 ZEAL, unstakes all but 1 wei, and donates X/2 = 500 ZEAL through addRewards. The rate becomes (1 + X/2) * 1e18. The next user stakes X = 1,000 ZEAL and receives 1 share. The attacker redeems their 1 share for 750 ZEAL. Profit against the 501 ZEAL they started with is 250 ZEAL minus 1 wei, which is X/4 - 1. The offset control rejects the victim stake.

## Background

Hexens' May 2025 Zealous review, ZLS1-2. ZEALInfinityPool.stake prices shares as amount * PRECISION / currentRate, and currentRate is (totalStaked + totalRewards) * PRECISION / xSupply. addRewards increases totalRewards without minting shares. The report's scenario, with zealPerBlock = 0 and a victim stake of X, leaves the attacker with profit X/4 - 0.5. The dead-share offset used by ZealousSwapPair stops the rate from being a single wei of supply. This run uses X = 1,000 ZEAL.

## The vulnerable code

```solidity
uint256 currentRate = (totalStaked + totalRewards) * PRECISION / xSupply;
// @> VULN: xMint rounds down, so an inflated rate mints 1 share for a full deposit
xMint = amount * PRECISION / currentRate;
```

## Root cause

Rounding down turns X / (1 + X/2) into 1 share once the attacker has left a single share against a donated X/2. The victim's whole deposit joins a pool that the attacker's one share owns half of.

## Preconditions

- The pool can be the first stake, so the attacker receives shares 1:1.
- addRewards increases totalRewards and does not mint shares.
- The next stake does not require the minted shares to be worth the deposit.

## Attack walkthrough

1. Stake 1 ZEAL. Unstake 1 ZEAL minus 1 wei. Supply is 1 share and totalStaked is 1 wei.
2. Donate 500 ZEAL. The rate is (1 + 500 ZEAL) * 1e18.
3. The victim stakes 1,000 ZEAL. xMint = 1000e18 / (500e18 + 1) = 1.
4. Supply is 2 shares against 1,500 ZEAL plus 1 wei. Redeeming 1 share pays 750 ZEAL.
5. End balance is 751 ZEAL minus 1 wei. Started at 501 ZEAL. Profit is 250 ZEAL minus 1 wei.
6. The offset control prices shares with a 1,000 unit virtual offset and reverts the victim stake.

## Diagrams

```mermaid
flowchart TD
    A["Stake 1 ZEAL then unstake down to 1 wei"] --> B["Donate 500 ZEAL through addRewards"]
    B --> C["Exchange rate is about 500 ZEAL per share"]
    C --> D["Victim stakes 1000 ZEAL"]
    D --> E["VULN rounds that stake to 1 share"]
    E --> F["Attacker redeems 1 share for 750 ZEAL"]
    F --> G["Profit is 250 ZEAL minus 1 wei"]
    C --> H["Control uses a virtual offset and reverts the stake"]
```

## Impact

The next staker deposits 1,000 ZEAL and receives 1 share of a pool the attacker also has 1 share of. The attacker, who put in 1 ZEAL plus a 500 ZEAL donation, withdraws 750 ZEAL. Net profit is 250 ZEAL minus 1 wei. The victim's remaining share is backed by about 750 ZEAL, so about 250 ZEAL of their deposit was taken. The control reverts the victim's stake and the victim keeps 1,000 ZEAL.

## Remediation

Mint a block of dead shares on the first deposit, or revert when the shares being minted are worth less than the deposit. The offset control does the second.

## Fix

**Lock 1e9 dead shares on the first stake.** When the pool is empty, `stake()` now mints `DEAD_SHARES` (1e9) to `0x…dEaD` and gives the staker `amount - DEAD_SHARES`. Nothing else changes: the rate-based mint for later stakes, `addRewards()` and `unstake()` are as before, and the storage layout and interface stay the same apart from two public constants. This is the fix Zealous shipped in `ZEALInfinityPool.stake()` ([commit 59ea32a](https://github.com/zealousswap/zealous-swap-contracts/commit/59ea32ad7542997fc1056c5021dfd44b6c949ba8), refined in [0b884d1](https://github.com/zealousswap/zealous-swap-contracts/commit/0b884d14d919db6550cd3dbe76f8de60699eaa8b)).

```diff
 contract ZealPool {
     uint256 public constant PRECISION = 1e18;
+    // FIX: the first stake locks DEAD_SHARES (Zealous's minStakeAmount, 1e9) at a dead address
+    uint256 public constant DEAD_SHARES = 1e9;
+    address public constant DEAD_ADDRESS = 0x000000000000000000000000000000000000dEaD;
     ZealToken public immutable token;
@@
         uint256 xSupply = totalShares;
         if (xSupply == 0) {
             xMint = amount;
+            require(xMint > DEAD_SHARES, "Initial stake too small for dead shares"); // FIX
+            shares[DEAD_ADDRESS] += DEAD_SHARES; // FIX: dead shares nobody can unstake
+            totalShares += DEAD_SHARES; // FIX: supply never drops below DEAD_SHARES
+            xMint -= DEAD_SHARES; // FIX: the first staker pays for the dead shares
         } else {
```

**Why it stops the exploit.** The attack needs a supply of 1 share against 1 wei before the donation. With the fix the attacker's 1 ZEAL stake mints only 1e18 - 1e9 shares, so the same `unstake(1e18 - 1)` underflows with `Panic(0x11)` and the whole run reverts: the victim keeps 1,000 ZEAL and the attacker keeps its 501. If the attacker instead unstakes everything it can, 1e9 dead shares remain. A 500 ZEAL donation then raises the rate only to about 500 ZEAL per 1e9 shares. The victim's 1,000 ZEAL stake mints 1,999,999,999 shares worth 999.99999983 ZEAL, and the attacker ends with 0.999999999 ZEAL of its 501.

**Provenance.** Hexens recommended burning an initial amount of xZeal as dead shares, as `ZealousSwapPair` does. Zealous did that in `stake()`. Commit 59ea32a adds the first-stake branch with `minStakeAmount` dead shares. [a235205](https://github.com/zealousswap/zealous-swap-contracts/commit/a235205b58530198efcc9106867c8b9c3f2a64c3) mints them to `0x…dEaD` instead of `address(0)`. 0b884d1 ("Remediation - ZLS1-2") sets `xMint = _amount` and `deadShares = minStakeAmount`. The model pool has no `minStakeAmount`, so the patch uses a constant of 1e9, the shipped default. It records the dead shares in the model's `shares` mapping and `totalShares` instead of minting xZeal.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user.sol](patch/src/test/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user.sol);
the tests are in
[test/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user_patch.sol](test/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user_patch.sol).

```bash
cd 62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rounds_next_stake_to_one_share` (control, original code) | PASS: profit 250 ZEAL minus 1 wei, victim holds 1 share |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; attacker 501 ZEAL, victim 1,000 ZEAL, pool empty |
| `test_patched_inflationAttemptUnprofitable` (attack adapted to the dead shares) | PASS: victim mints 1,999,999,999 shares worth 999.99999983 ZEAL; attacker ends with 0.999999999 ZEAL |
| `test_patched_honestStakeAndUnstake` (functionality) | PASS: first staker gets 100e18 - 1e9 shares; after a 10 ZEAL reward a second staker is priced at 1.1 and gets 100 ZEAL back (minus 1 wei); the first staker gets 109.9999999989 ZEAL |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" shows the first stake locking the 1e9 dead shares.

## How to reproduce

```bash
cd 62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user_exp
forge test -vv
```

test_exploit_rounds_next_stake_to_one_share asserts profit of 250e18 - 1 and a victim share balance of 1. test_control_offset_rejects_inflated_stake asserts the victim keeps 1,000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user.md
- Hexens Zealous report, 26 May 2025: https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2025-05-26-Zealous.md
