# Bonzo AToken: a 1 wei share takes the next 10 ether deposit

> **Vulnerability classes:** vuln/arithmetic · vuln/defi

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC.
> PoC: [test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp.sol](test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 ether of the next depositor's underlying |
| **Protocol** | Bonzo Finance AToken |
| **Bug class** | First-deposit share inflation |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma.md) |
| **Report** | [Halborn, Bonzo Finance Contracts](https://www.halborn.com/audits/bonzo/finance-contracts) |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

The AToken mint is `shares = amount * supply / pool` with no zero-share check and no initial dead shares. The attacker deposits 1 wei, donates 10 ether, and the victim's 10 ether deposit rounds to 0 shares. Withdrawing the 1 wei share pays the whole pool. Profit is the victim's 10 ether. The control reverts on a 0-share mint and the victim keeps the 10 ether.

## The vulnerable code

```solidity
if (supply == 0) {
    shares = amount;
} else {
    // @> VULN: rounds to 0 when pool has been donated above the victim's deposit
    shares = amount * supply / pool;
}
underlying.transferFrom(msg.sender, address(this), amount);
```

## Root cause

Share price is `pool / supply`. One share against a donated pool prices the next deposit below 1 share, and the division rounds down. The underlying is still transferred. Halborn's note is this first-deposit inflation of the AToken index / share balance, and the fix they give is `require(_shares != 0)` plus a dead initial mint.

## Preconditions

- `deposit` is permissionless. The pool has not been seeded with dead shares.
- Attacker deposits 1 wei and then transfers 10 ether straight to the AToken.
- Victim deposits 10 ether.

## Attack walkthrough

1. Deposit 1 wei into an empty pool and receive 1 share.
2. Donate 10 ether so the pool balance moves without a mint.
3. Victim deposits 10 ether. Shares compute to 0.
4. The 10 ether is still transferred in.
5. Burn the 1 share. It redeems the entire pool.
6. The profit above seed plus donation is the victim's 10 ether.

## Diagrams

```mermaid
flowchart TD
  A["Deposit 1 wei, receive 1 share"] --> B["Donate 10 ether into the pool"]
  B --> C["VULN: victim deposit mints 0 shares"]
  C --> D["10 ether is pulled anyway"]
  D --> E["1 share withdraws the victim's 10 ether"]
```

## Impact

The victim loses all 10 ether. The attacker net profit is 10 ether. With `require(shares != 0)` the victim's deposit reverts and their balance stays 10 ether.

## Remediation

Reject a mint of 0 shares, and seed the pool with dead shares (the note's 1,000-share initial mint to the zero address) so a donation cannot move the price that far.

## Fix

**Lock 1000 dead shares on the first deposit and refuse a mint of 0 shares.** `AToken.deposit()`
gets both AToken-level checks Halborn recommended: the first deposit mints `MINIMUM_LIQUIDITY`
(1000) shares to `address(0)` out of the depositor's amount, and every deposit must mint a
non-zero number of shares. The share formula, `withdraw()`, the storage layout and the
`deposit`/`withdraw` interface are unchanged; the only addition is the public constant
`MINIMUM_LIQUIDITY`. `ATokenFixed` is left as the PoC wrote it.

```diff
         if (supply == 0) {
-            shares = amount; // S:first
+            require(amount > MINIMUM_LIQUIDITY, "INSUFFICIENT_FIRST_DEPOSIT"); // FIX: first deposit must cover the locked shares
+            shares = amount - MINIMUM_LIQUIDITY; // FIX: first depositor pays for the 1000 dead shares
+            balanceOf[address(0)] += MINIMUM_LIQUIDITY; // FIX: lock 1000 shares at address(0)
+            supply = MINIMUM_LIQUIDITY; // dead shares stay in totalSupply
         } else {
             // @> VULN: rounds to 0 when pool has been donated above the victim's deposit
             shares = amount * supply / pool; // S:vuln
         }
+        require(shares != 0, "zero shares minted"); // FIX: Halborn, refuse a mint of 0 shares
         underlying.transferFrom(msg.sender, address(this), amount); // S:pull
         totalSupply = supply + shares; // S:sup
         balanceOf[msg.sender] += shares; // @@credit
@@
         underlying.transfer(msg.sender, amount); // S:wsend
     }
+
+    // FIX: Halborn's 1,000-share initial mint to the zero address (constant, no storage).
+    uint256 public constant MINIMUM_LIQUIDITY = 1000;
 }
```

**Why it stops the exploit.** The attack needs the attacker to own the entire share supply of an
empty pool for 1 wei, so that a 10 ether donation can push the victim's share count down to 0.
With the fix a first deposit has to exceed 1000 wei, and 1000 of its shares are locked at
`address(0)`. The PoC's 1 wei deposit reverts with `INSUFFICIENT_FIRST_DEPOSIT`, the whole
`run()` is rolled back, and the victim's 10 ether is never pulled. Any later deposit that would
still round to 0 shares reverts with `zero shares minted` and the depositor keeps their tokens.

**Provenance.** Halborn HAL-04 recommends the 1000-share mint to the zero address and
`require(_shares != 0, "zero shares minted")`
([report](https://www.halborn.com/audits/bonzo-finance/smart-contract-assessment-78bdba)).
Bonzo marked the finding Solved by adding `LendingPoolPeriphery.initializeAndDeposit`
([commit 6103d6c](https://github.com/Bonzo-Labs/bonzo-finance-contracts/commit/6103d6c38751db070d7ae44ae01794548db2adb9)),
which atomically initializes an aToken and makes a first `LendingPool` deposit. That helper
does not change `AToken.mint`, and this PoC's attacker deploys the vault and calls `deposit()`
directly, so a permissionless periphery would not stop the model. The live `AToken` already
had `require(amountScaled != 0)`. The patch applies Halborn's two AToken checks to the reduced
`deposit()`. The finding's sample subtracts 1000 and would underflow on a 1 wei first deposit;
the patch states the same condition as `require(amount > MINIMUM_LIQUIDITY)`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma.sol](patch/src/test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma.sol);
[test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_patch.sol](test/51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_patch.sol)
runs the same `Exploit` against it.

```bash
cd 51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_donationRoundsVictimSharesToZero` (control, original code) | PASS: victim minted 0 shares; 10 ether moved to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_FIRST_DEPOSIT`; victim keeps 10 ether, sink holds 0 |
| `test_patched_depositsAndWithdrawalsStillWork` (pool still works) | PASS: first deposit mints amount - 1000, a second deposit mints proportional shares, both withdraw; a zero-share deposit reverts with `zero shares minted` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `deposit()`. "Go to the fix" stops on the first-deposit check that
refuses the attacker's 1 wei.

## How to reproduce

```bash
cd 51950-price-inflation-in-atoken-halborn-bonzo-finance-contracts-ma_exp
forge test -vv
```

`run()` is the harm path. The control test uses the corrected comparison or guard and does not produce the loss number.
