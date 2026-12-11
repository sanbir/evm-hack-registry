# Ammplify: a maker callback moves the spot and the mint spends taker collateral

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/oracle/spot-price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by.md -->
<!-- date: 2025-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Maker nets 9,910 token1. The diamond's 10,000 token1 of taker collateral is spent by the mint |
| **Vulnerable contract** | `Diamond.newMaker` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Mint amounts after the RFT callback are not checked against the quote |

## TL;DR

`newMaker` quotes 10 token0 at price 100, charges the maker that amount, then calls the maker from `RFTLib.settle`. The callback moves the pool to price 10,000. The mint then pulls 10,000 token1 from the diamond, which is holding taker collateral. The maker swaps back, receives that 10,000 token1, and keeps a net 9,910 after the 90 token1 spent to move the price. Checking the minted amounts against the quote reverts and leaves the 10,000 token1 in place.

## Background

Sherlock's September 2025 Ammplify contest, issue 58 (H-2), reported by panprog. `Maker.newMaker` and `adjustMaker` call `RFTLib.settle` and then `PoolWalker.settle`. The second call mints at whatever the spot is after the callback. The diamond holds taker collateral and unclaimed fees at the same address that pays the mint. The numbers below are the report's trace: price 100 to 10,000, quote of 10 token0, mint of 10,000 token1, net 9,910 token1.

## The vulnerable code

```solidity
IPayer(payer).tokenRequestCB();
(, uint256 spent) = pool.mintFrom(address(this));
// @> VULN: the minted token1 is not checked against the amount quoted and charged
spent1 = spent;
```

The quote at price 100 was 10 token0 and 0 token1. `spent` is 10,000 token1. Nothing compares them.

## Root cause

The charge is computed before an untrusted callback, and the mint is executed after it, against the diamond's own balances. The callback is allowed to change the pool spot. The amounts the pool then requests are paid from taker collateral.

## Preconditions

- The pool price is 100. Taker collateral on the diamond is 100 token0 and 10,000 token1.
- Liquidity quoted at price 100 costs 10 token0. The same liquidity at price 10,000 costs 10,000 token1.
- The maker can move the spot inside `tokenRequestCB` and move it back after `newMaker` returns.

## Attack walkthrough

1. The diamond holds 100 token0 and 10,000 token1.
2. `newMaker` quotes 10 token0 and pulls that from the maker.
3. The callback pays 90 token1, receives 0.09 token0, and sets the price to 10,000.
4. The mint pulls 10,000 token1 from the diamond. `spent1` is stored with no comparison to the quote.
5. The maker swaps back to price 100, receives 10,000 token1, and withdraws 10 token0 of liquidity.
6. Token1 profit is 10,000 minus the 90 spent to move the price, which is 9,910. The control reverts on the mismatch and the 10,000 token1 stays.

## Diagrams

```mermaid
flowchart TD
    A["Taker collateral is 100 token0 and 10000 token1 at price 100"] --> B["newMaker quotes 10 token0 and charges the maker"]
    B --> C["Callback moves the price to 10000 for 90 token1"]
    C --> D["VULN mint pulls 10000 token1 from the diamond"]
    D --> E["Swap back pays the maker 10000 token1"]
    E --> F["Net token1 profit is 9910 and diamond token1 is 0"]
    C --> G["Control requires the mint amounts to match the quote"]
    G --> H["The call reverts and the 10000 token1 stays"]
```

## Impact

The maker's token1 balance increases by 9,910. The diamond, which held 10,000 token1 of taker collateral, is left at 0 token1 and still holds the 10 token0 the maker paid. A quote that matches the mint leaves that 10,000 token1 untouched. Moving the price before a checked mint reverts and restores the collateral.

## Remediation

After the mint, require the token amounts pulled from the diamond to equal the amounts charged to the user, which is the mitigation in issue 58.

## Fix

**Reject the maker mint if the pool price moved during the payer callback.** `newMaker` now
remembers the pool price its charge was quoted at, requires the price to be unchanged after
`tokenRequestCB`, and requires the mint to spend no more than the maker was charged. Storage
layout and the external interface are unchanged. This is the check Ammplify shipped in
`PoolWalker.settle` ([AmmplifyPublic commit fbb4535](https://github.com/itos-finance/AmmplifyPublic/commit/fbb45350e8f816ec306e4a67d2690a976cc6f4cf)).

```diff
     function newMaker(address payer) external {
         (uint256 charge0, uint256 charge1) = pool.quote();
+        uint256 quotedPrice = pool.price(); // FIX: remember the price the charge was computed at
         charged0 = charge0;
         if (charge0 > 0) token0.pull(payer, charge0);
         if (charge1 > 0) token1.pull(payer, charge1);
         IPayer(payer).tokenRequestCB();
-        (, uint256 spent) = pool.mintFrom(address(this));
-        // @> VULN: the minted token1 is not checked against the amount quoted and charged
+        require(pool.price() == quotedPrice, "stale pool price"); // FIX: the callback may not move the pool
+        (uint256 spent0, uint256 spent) = pool.mintFrom(address(this));
+        require(spent0 <= charge0 && spent <= charge1, "mismatched settlement balance"); // FIX: spend <= charge
         spent1 = spent;
     }
```

**Why it stops the exploit.** The attack needs the mint to run at the price the callback set,
10,000, after the maker was charged at price 100. With the fix, `newMaker` compares the pool
price after `tokenRequestCB` with the quoted one and reverts with `stale pool price` before
`mintFrom` runs. The revert unwinds the callback's swap and the 10 token0 charge, so the
diamond's 10,000 token1 of taker collateral is never spent and the maker gains nothing. The
spend check after the mint is a second guard: the mint may never pull more than was charged.

**Provenance.** Sherlock issue 58 recommends verifying that the amounts spent by the Uniswap
mint match the amounts charged. Ammplify's commit fbb4535 ("Add check for stale pool price and
balance overestimation in PoolWalker") adds both a `StalePoolPrice` check (the pool's
`sqrtPriceX96` must equal the price the quote used) and a `MismatchedSettlementBalance` check
(the diamond's actual balance spend may not exceed the expected spend) to `PoolWalker.settle`,
which runs right after `RFTLib.settle`. The commit does not cite the issue number; it is
matched by content. This PoC has no separate `PoolWalker`, so both checks go into
`Diamond.newMaker` around the mint; the spend is taken from `mintFrom`'s return values rather
than balance deltas, and string reasons replace the custom errors.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by.sol](patch/src/test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by.sol);
[test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by_patch.sol](test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_steals_9910_token1` (control, original code) | PASS: maker charged 10 token0, mint spends 10,000 token1, maker nets 9,910 token1, diamond token1 is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stale pool price`; maker keeps 90 token1 and 20 token0, nothing minted; with collateral in place the diamond keeps 10,000 token1 and 100 token0 |
| `test_patched_honestMakerAtPrice100` (functionality) | PASS: maker charged 10 token0, mint spends 10 token0 and no token1, taker collateral untouched |
| `test_patched_honestMakerAtPrice10000` (functionality) | PASS: at price 10,000 the maker pays 10,000 token1 and the mint spends exactly that; taker collateral untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the price check in `newMaker` that
now reverts after the callback moved the pool.

## How to reproduce

```bash
cd 63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by_exp
forge test -vv
```

`test_exploit_steals_9910_token1` asserts a 9,910 token1 profit, a 10 token0 charge, a 10,000 token1 mint, and an empty diamond token1 balance. `test_control_matching_quote_leaves_taker_collateral` leaves the 10,000 token1 in place. `test_control_reverts_if_callback_moves_the_price` reverts with the mismatch and the collateral is unchanged. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by.md
- Sherlock issue 58: https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/58
- Blamed calls: https://github.com/sherlock-audit/2025-09-ammplify/blob/main/Ammplify/src/facets/Maker.sol#L49-L50
