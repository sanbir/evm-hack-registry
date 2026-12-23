# Buffer `BufferBinaryPool.send()` permanently locks LP funds on an early exercise

> **Vulnerability classes:** vuln/dos/frozen-funds · impact/loss-of-funds/locked-funds · novelty/variant
>
> **Reproduction:** the test deploys the REAL audited Buffer v2.5 `BufferBinaryPool` +
> `BufferBinaryOptions` + `OptionsConfig`, opens a real option that locks 100 USDC of LP
> liquidity, then exercises it EARLY through the real `unlock → _exercise → pool.send` path.
> The early exercise pays a partial `profit < lockedAmount`, and the pool's `send()` unlocks
> only the amount paid — leaving the remainder counted as locked forever and blocking the
> LP's withdrawal.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex.md -->
<!-- date: 2023-07 -->

## Root cause

When an option is exercised, [`BufferBinaryOptions._exercise`](src/core/BufferBinaryOptions.sol)
computes the payout. For an EARLY exercise (`option.expiration > closingTime`) the payout is a
partial Black–Scholes value, strictly less than the locked size:

```solidity
if (option.expiration > closingTime) {
    profit = (option.lockedAmount * OptionMath.blackScholesPriceBinary(...)) / 1e8; // < lockedAmount
} else {
    profit = option.lockedAmount;
}
pool.send(optionID, user, profit);
```

The pool's [`send`](src/core/BufferBinaryPool.sol) then decrements `lockedAmount` by the amount
**sent**, not by the full option size it is unlocking:

```solidity
uint256 transferTokenXAmount = tokenXAmount > ll.amount ? ll.amount : tokenXAmount;
ll.locked = false;                                    // the whole option is now closed
lockedPremium = lockedPremium - ll.premium;
lockedAmount  = lockedAmount - transferTokenXAmount;  // @> only the PARTIAL payout is unlocked
tokenX.safeTransfer(to, transferTokenXAmount);
```

The option is fully closed (`ll.locked = false`, NFT burned), yet `lockedAmount` is only reduced
by `profit`. The `lockedAmount - profit` remainder stays counted as locked **forever**. Because
`availableBalance() = totalTokenXBalance() - lockedAmount`, that remainder is permanently
subtracted from what LPs can withdraw — even though the tokens physically sit in the pool with no
option backing them.

## Exploit walkthrough (numbers from the test)

- An LP seeds the pool with **1,000 USDC**.
- A trader opens an option locking **100 USDC** (`lockedAmount = 100`, `premium = 50`).
- The trader exercises **early** (1,800s before expiry) at an at-the-money price, so the binary
  pays a partial **~49.86 USDC** (`profit < 100`).
- `send()` unlocks only ~49.86, so `lockedAmount` is stuck at **~50.14 USDC** even though the
  option is fully closed.
- `availableBalance()` is now permanently short by ~50.14. The sole LP owns 100% of the pool but
  their full-share `withdraw()` **reverts** with `"Pool: Not enough funds on the pool contract."`
  The ~50.14 USDC is locked forever.

```mermaid
flowchart TD
    A[LP provides 1,000 USDC] --> B[Trader opens option: lockedAmount = 100]
    B --> C[Early exercise: BSM profit = 49.86]
    C --> D["pool.send(user, 49.86)"]
    D --> E["lockedAmount -= 49.86 (NOT 100)"]
    E --> F["lockedAmount stuck at 50.14 forever"]
    F --> G["availableBalance short by 50.14 → LP withdrawal reverts"]
```

**Negative control (in the same test):** a FULL exercise (`closingTime >= expiration`, so
`profit == lockedAmount`) unlocks the entire amount and leaves `lockedAmount == 0` — proving the
lock is caused specifically by the partial-payout branch of `send()`.

## Fix

**Redeem the full locked amount to the options contract on exercise.** On exercise, `_exercise` now calls `pool.send` with `option.lockedAmount` to the options contract, pays `profit` to the user, and returns any remainder to the pool. `send()` therefore unlocks the full option size. Storage layout and the pool's external interface are unchanged. This is the fix Buffer shipped ([PR #7](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/pull/7)).

```diff
-        pool.send(optionID, user, profit);
+        pool.send(optionID, address(this), option.lockedAmount);
+        tokenX.safeTransfer(user, profit);
+        if (profit < option.lockedAmount) {
+            tokenX.safeTransfer(address(pool), option.lockedAmount - profit);
+        }
```

**Why it stops the exploit.** The early exercise still computes a partial profit of 49.862411 USDC against a 100 USDC lock. The pool now sends the full 100 USDC to the options contract, so `send()` subtracts 100 from `lockedAmount` and the lock returns to 0. The options contract pays 49.862411 USDC to the trader and returns 50.137589 USDC to the pool. The Playground `run()` still requires `lockedAmount == amount - profit` and `lockedAmount > 0`, so it reverts with `no funds locked`. The sole LP can withdraw the full share of 1,000.137589 USDC.

**Provenance.** 0x52 recommended that `BufferBinaryPool.send` always unlock the entire option amount. Buffer shipped a different change in [PR #7](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/pull/7): redeem `option.lockedAmount` to the options contract, send `profit` to the user, and return the remainder to the pool. This patch applies that payout path. The same PR also moved `LpProfit`/`LpLoss` onto the options contract and reformatted `BufferBinaryPool`; those unrelated changes are omitted. The patched Options copy re-points relative imports so it compiles from `patch/src`; those lines change no logic. The Playground exploit copy only changes its imports so `Exploit` deploys the patched Options.

**Verified with Foundry.** The patched Options contract is [patch/src/src/core/BufferBinaryOptions.sol](patch/src/src/core/BufferBinaryOptions.sol); the Playground exploit copy that deploys it is [patch/src/test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex.sol](patch/src/test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex.sol); [test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex_patch.sol](test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex_patch.sol) runs the same early-exercise path against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H02_partialExerciseLocksLpFundsForever` (control, original code) | PASS: partial profit 49.862411 USDC, `lockedAmount` stuck at 50.137589 USDC, full-share LP withdrawal reverts |
| `test_H02_fullExerciseLocksNothing` (control, original code) | PASS: full exercise pays 100 USDC and leaves `lockedAmount == 0` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no funds locked`; after the same early exercise `lockedAmount` is 0 and the LP withdraws 1,000.137589 USDC |
| `test_patched_earlyAndFullExerciseStillPayAndUnlock` (functionality) | PASS: early exercise pays a partial profit and unlocks all; a later full exercise pays 100 USDC; the LP withdraws |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops in `BufferBinaryOptions._exercise` on the changed `pool.send(optionID, address(this), option.lockedAmount)` line. The beats that follow show `send()` subtracting the full 100 USDC from `lockedAmount`, the 49.862411 USDC payout to the trader, and the 50.137589 USDC remainder going back to the pool.

## Reproduction

- Registry PoC: `_shared/run-poc/run_poc.sh 55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex_exp -vvvvv`
- Real audited source under `src/` at commit `84b6060b4447b2550de595202e8820c7f515988b`.
