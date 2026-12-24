# Kerberus / kTAF Exploit — A Withdrawal Worth 1.99 Tokens Burned Only 1, and the Other One Covered a Loan

> **Vulnerability classes:** vuln/arithmetic/rounding-direction · vuln/arithmetic/rounding · vuln/logic/price-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [CErc20Immutable.sol](sources/CErc20Immutable_f5140f/CErc20Immutable.sol),
> [AssetToken.sol](sources/AssetToken_f573E6/AssetToken.sol),
> [Unitroller.sol](sources/Unitroller_959Fb4/Unitroller.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **8,187.51 DAI**, all the DAI in the `kDAI` market. The attacker also left with 3,300 TAF from a liquidated borrower, for which they had repaid 3,300 DAI |
| **Vulnerable contract** | `kTAF` (CErc20Immutable / Compound fork) — [`0xf5140fC35C6f94D02d7466f793fEB0216082d7E5`](https://etherscan.io/address/0xf5140fc35c6f94d02d7466f793feb0216082d7e5#code) |
| **Drained market** | `kDAI` (CErc20Immutable) — [`0xE5C6c14F466A4F3A73eCEc7F3aAaA15c5EcBc769`](https://etherscan.io/address/0xE5C6c14F466A4F3A73eCEc7F3aAaA15c5EcBc769) |
| **Collateral underlying** | `TAF` = `AssetToken` — [`0xf573E6740045b5387F6d36a26B102C2adF639af5`](https://etherscan.io/address/0xf573E6740045b5387F6d36a26B102C2adF639af5) |
| **Comptroller (Unitroller)** | [`0x959Fb43EF08F415da0AeA39BEEf92D96f41E41b3`](https://etherscan.io/address/0x959Fb43EF08F415da0AeA39BEEf92D96f41E41b3) (impl `0x2b26c6...d95b`) |
| **Attacker EOA** | [`0x9b99d7ce9e39c68ab93348fd31fd4c99f79e4b19`](https://etherscan.io/address/0x9b99d7ce9e39c68ab93348fd31fd4c99f79e4b19) |
| **Attacker contract** | [`0xa6d35c97bd00b99a962393408aaa9eb275a45c5e`](https://etherscan.io/address/0xa6d35c97bd00b99a962393408aaa9eb275a45c5e) |
| **Attack tx** | [`0x325999373f1aae98db2d89662ff1afbe0c842736f7564d16a7b52bf5c777d3a4`](https://etherscan.io/tx/0x325999373f1aae98db2d89662ff1afbe0c842736f7564d16a7b52bf5c777d3a4) |
| **Chain / fork block / date** | Ethereum mainnet / `18,385,885` / October 2023 |
| **Compiler** | `kTAF`/`kDAI`: Solidity `v0.5.12`, optimizer 200 runs · `AssetToken`/`Comptroller`: `v0.5.16` |
| **Bug class** | `redeemUnderlying()` rounds the number of burned cTokens **down**. In a market with only 2 units of cTAF, this leaves half of the collateral value behind after all TAF has been paid out |

---

## TL;DR

Kerberus was a small copy of the lending protocol **Compound v2**. You deposit a token, you get cTokens as a receipt, and you can borrow against them. If
you ask for a certain amount of your deposit back, the market calculates how many cTokens to burn. It **rounds this number down**.

Normally a cToken unit is worth almost nothing, so the rounding doesn't matter. The attacker made one unit worth **1,650 TAF**, which is
$1,650. Then one lost unit was a lot of money:

1. Each round starts with 3,300 TAF. A helper contract deposits them, redeems all but **2 units** of cTAF and sends the TAF back to the market as a
   gift. Now 2 units stand for 3,300 TAF ([output.txt:6294](output.txt)).
2. It borrows **1,320 DAI** from the other market, `kDAI` ([output.txt:6332](output.txt)).
3. It asks for 3,300 TAF minus 1 wei. This is worth 1.99… units, and the market burns only **1** ([output.txt:6390](output.txt)). So the helper has all
   its TAF back, and still 1 unit.
4. The market checks the loan: one unit left × 1,650 TAF × 80% = **1,320 DAI**. That is exactly enough, so it allows the withdrawal. But there is no TAF left behind
   this unit.
5. The attacker repeats this with nine helpers until `kDAI` is empty: **8,187.51 DAI** profit ([output.txt:1566](output.txt)).

---

## Background — the protocol

| Market | Deposit token | Role in the attack |
|---|---|---|
| `kTAF` | TAF, price $1 | Collateral. 80% of its value can be borrowed |
| `kDAI` | DAI, price $1 | The market that lost its money |

A receipt token (cToken) has an exchange rate:

`exchange rate = (tokens in the market + loans − reserves) ÷ number of cTokens`

At the start, one unit of cTAF was worth only 0.0000000002 TAF ([output.txt:1638](output.txt)). There was one TAF depositor with 3,300 TAF. They had borrowed 3,486 DAI and could
be liquidated.

There are two ways to withdraw:

- `redeem(n)`: burn *n* cTokens and get what they are worth.
- `redeemUnderlying(x)`: get exactly *x* tokens and burn as many cTokens as needed.

The second one has the error.

---

## The vulnerable code

### 1. The burned amount is rounded down

```solidity
/*
 * We get the current exchange rate and calculate the amount to be redeemed:
 *  redeemTokens = redeemAmountIn / exchangeRate
 *  redeemAmount = redeemAmountIn
 */
(vars.mathErr, vars.redeemTokens) = divScalarByExpTruncate(redeemAmountIn, ...exchangeRateMantissa);  // ⚠️ 1.99… becomes 1
...
vars.redeemAmount = redeemAmountIn;                                                                   // but the full amount is paid
```
([CErc20Immutable.sol:1720-1733](sources/CErc20Immutable_f5140f/CErc20Immutable.sol#L1720-L1733), shortened)

### 2. The loan check gets the rounded number and the old exchange rate

```solidity
uint allowed = comptroller.redeemAllowed(address(this), redeemer, vars.redeemTokens);   // "may this user burn 1 unit?"
```
([CErc20Immutable.sol:1736-1739](sources/CErc20Immutable_f5140f/CErc20Immutable.sol#L1736-L1739))

The Comptroller calculates: 2 units − 1 unit = 1 unit, at 1,650 TAF. It doesn't know that **all** of the TAF is about to leave.

### 3. A gift can raise the exchange rate

```solidity
uint totalCash = getCashPrior();     // the TAF balance of the market, so a simple transfer counts too
```
([CErc20Immutable.sol:1418-1447](sources/CErc20Immutable_f5140f/CErc20Immutable.sol#L1418-L1447))

---

## Root cause

If a user takes tokens out, the protocol must round **against the user**: burn at least as much as the tokens are worth. Compound v2 rounds in the user's favour
here. The error is at most one unit.

How much is one unit worth? This is where the gift comes in. It makes one unit extremely valuable, so the error becomes large as well. Both parts
together make the attack:

| | Without the gift | With the gift |
|---|---:|---:|
| Units of cTAF in the market | 16,499,999,999,999 | 2 |
| Value of one unit | 0.0000000002 TAF | **1,650 TAF** |
| Largest rounding error | 0.0000000002 TAF | almost **1,650 TAF** |

**Why the gift alone is not enough.** After the gift, the helper's 2 units are really worth 3,300 TAF, because the TAF is in the market. A loan of 1,320 DAI against
them is well covered. The attacker would lose their TAF if they walked away. They profit only because they get the TAF
back **and** keep one unit. With correct rounding, the withdrawal burns both units, and the check says no.

This is the same error as in the Hundred Finance hack of April 2023.

---

## Preconditions

- **An almost empty market.** The attacker must own all cTokens, to bring them down to 2 units. They bought out the only depositor by liquidation.
- **TAF counts as collateral** for loans in other markets.
- **Transfers to the market change the exchange rate.**
- **4,000 DAI for a moment**, to repay the depositor's loan. Balancer lends this without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

### Part A: get the 3,300 TAF

The only depositor can be liquidated. The attacker repays their loan in 28 steps, 3,300 DAI altogether, and receives all their cTAF
([output.txt:1770](output.txt) to [:6097](output.txt)). They change it into 3,300 TAF ([output.txt:6134](output.txt)). `kDAI` now has 11,487.51 DAI.

### Part B: nine rounds, each with a new helper

| Step | Call | Result | Trace |
|---|---|---|---|
| 1 | Send 1 wei of TAF to the market | Makes the later amount slightly less than 2 full units | [:6164](output.txt) |
| 2 | `mint` with the rest of the TAF | 16,499,999,999,999 units | [:6207](output.txt) |
| 3 | `redeem` all but 2 units | Almost all TAF is back | [:6255](output.txt) |
| 4 | Send this TAF to the market as a gift | 2 units = 3,300 TAF | [:6267](output.txt) |
| 5 | `borrow(1,320 DAI)` | Allowed: the limit is 2,640 | [:6332](output.txt) |
| 6 | `redeemUnderlying(3,300 TAF − 1 wei)` | Burns **1** unit and pays all the TAF | [:6342-6390](output.txt) |
| 7 | Liquidate the helper with 1 wei of DAI and redeem its last unit | The market is empty again for the next round | [:6535-6568](output.txt) |

Rounds 1 to 8 borrow 1,320 DAI each. Round 9 takes the last 927.51 DAI ([output.txt:10036](output.txt)).

---

## Profit / loss accounting

| Item | DAI |
|---|---:|
| Flash loan in and out | 0 |
| Repaid for the first borrower | −3,300.00 |
| Borrowed in nine rounds and never repaid | +11,487.51 |
| **Profit** | **+8,187.51** |

The attacker also has the 3,300 TAF that they got for the 3,300 DAI. `kDAI` had 8,187.51 DAI before the attack and nothing afterwards.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor H as Helper contract
    participant T as kTAF market
    participant C as Comptroller (loan check)
    participant D as kDAI market

    H->>T: mint with 3,300 TAF
    H->>T: redeem all but 2 units
    H->>T: send 3,300 TAF as a gift
    Note over T: 2 units, each worth 1,650 TAF
    H->>D: borrow 1,320 DAI
    D-->>H: 1,320 DAI
    H->>T: redeemUnderlying(3,300 TAF - 1 wei)
    T->>T: 1.99 units, rounded down to 1
    T->>C: may the helper burn 1 unit?
    C-->>T: yes: 1 unit x 1,650 x 80% = 1,320
    T-->>H: 3,300 TAF - 1 wei
    Note over T: 1 unit left, but no TAF behind it
```

### One rounding, two results

```mermaid
flowchart TD
    Q["Asked for: 3,300 TAF minus 1 wei<br/>= 1.99… units of cTAF"] --> D{"Round which way?"}
    D -- "down (the bug)" --> O["Burn 1 unit, pay all TAF"]
    O --> L["1 unit left, counted as 1,650 TAF"]
    L --> OK(["Loan check passes:<br/>1,320 DAI is gone"])
    D -- "up (the fix)" --> T["Burn 2 units"]
    T --> N["No collateral left for the loan"]
    N --> R(["Loan check fails:<br/>no TAF is paid out"])

    style O fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OK fill:#ffcdd2,stroke:#c62828
    style R fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **2 units.** The market must round 1.99… down to 1. With only 1 unit, the result would be 0.99…, rounded down to 0. Two are enough so that one is burned and one stays.
- **1 wei of TAF** at the start. It makes the requested amount a little smaller than the value of 2 units.
- **1,320 DAI.** This is 80% of 1,650, the value of the one unit that stays. With one wei more, the check would fail.
- **4,000 DAI flash loan.** Covers the 3,300 DAI for the liquidation.

---

## Remediation

1. **Round against the user.** `redeemUnderlying()` must round the burned cTokens up. This is the fix below.
2. **Never let a market become almost empty.** Lock a small first deposit forever. Then the value of one unit can't be pushed up like this.
3. **Count deposits yourself** instead of using the token balance. Then gifts don't change the exchange rate.
4. **Don't accept a new, empty market as collateral.** First make deposits, then switch the collateral on.

---

## Fix

**Round the cTokens burned by `redeemUnderlying` up, not down.** In `redeemFresh()`, when a caller
asks for an amount of underlying, the number of cTokens to burn (`redeemAmountIn / exchangeRate`)
is now rounded up whenever the division is inexact. Nothing else changes: same storage layout, same
interface, the exchange-rate formula itself is untouched.

```diff
             (vars.mathErr, vars.redeemTokens) = divScalarByExpTruncate(redeemAmountIn, Exp({mantissa: vars.exchangeRateMantissa}));
             if (vars.mathErr != MathError.NO_ERROR) {
                 return failOpaque(Error.MATH_ERROR, FailureInfo.REDEEM_EXCHANGE_AMOUNT_CALCULATION_FAILED, uint(vars.mathErr));
+            }
+
+            /* Round redeemTokens up: never burn fewer tokens than redeemAmountIn is worth */
+            (vars.mathErr, vars.redeemAmount) = mulScalarTruncate(Exp({mantissa: vars.exchangeRateMantissa}), vars.redeemTokens);
+            if (vars.mathErr == MathError.NO_ERROR && vars.redeemAmount != redeemAmountIn) {
+                vars.redeemTokens = vars.redeemTokens + 1;
             }
 
             vars.redeemAmount = redeemAmountIn;
```

**Why it stops the exploit.** The donation only inflates the exchange rate; the theft comes from
a rounding error at the end of each helper cycle. In the trace, the helper's
`redeemUnderlying(3,299.999…999 TAF)` at a rate of `1.65e39` works out to 1.999… cTAF wei, and
`divScalarByExpTruncate` truncates that to **1**
([output.txt:6342-6390](output.txt): `redeemAllowed(…, 1)`, `Redeem(… redeemTokens: 1)`). So the helper
receives all the TAF but keeps 1 wei of cTAF. At the inflated rate that wei is still valued at 1,650
TAF, and 80% of it is exactly the 1,320 DAI it borrowed, so the Comptroller's liquidity check
passes. With the fix the helper must burn both of its 2 wei, the check sees 1,320 DAI of debt
with no collateral, and `redeemAllowed` rejects the withdrawal (`INSUFFICIENT_LIQUIDITY`). The
redeem pays out nothing, the helper has no TAF to return, its `TAF.transfer` reverts with
`SafeMath: subtraction overflow`, and the whole flash-loan transaction unwinds: `kDAI` keeps all
8,187.51 DAI. Without the rounding gift the manipulation gains nothing: the 2 wei are worth what was
donated, and a borrow against them is backed by that TAF.

**Provenance.** No Kerberus post-mortem, fix commit or patched redeploy was found; the public
entries (DeFiHackLabs, DeFiMon) only describe the exchange-rate manipulation. This is the same
Compound v2 rounding bug as the Hundred Finance exploit (April 2023), and the fix is the round-up
Venus added to `VToken._redeemFresh` after it
([VenusProtocol/isolated-pools@aa96690](https://github.com/VenusProtocol/isolated-pools/commit/aa966900ec5112e2e000ab25c2da851f3803489e)),
written with this contract's `Exponential`/`MathError` helpers. Unlike Venus, it also rounds a
truncated result of 0 up to 1, the safe direction. Only `kTAF` is patched: `kDAI` runs the same code,
but the attack does not call its `redeemUnderlying`. Items 2 and 3 of the
Remediation (a locked first deposit, counting deposits) are hardening that would also have made this
market far harder to manipulate.

**Verified with Foundry.** The patched source
([patch/src/CErc20Immutable.sol](patch/src/CErc20Immutable.sol)) is compiled with the on-chain
contract's exact compiler settings (solc 0.5.12, 200 runs) and etched over `kTAF` at the fork block
([patch/runtime/](patch/runtime/0xf5140fc35c6f94d02d7466f793feb0216082d7e5.hex)).
[test/kTAF_patch.sol](test/kTAF_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-10-kTAF_exp --match-path test/kTAF_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsKDai` (control, original code) | PASS: `kDAI` cash 8,187.51 DAI → 1 wei; attacker ends with 8,187.51 DAI and 3,300 TAF |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `SafeMath: subtraction overflow`; `kDAI` keeps 8,187.51 DAI, attacker gets 0 DAI and 0 TAF |
| `test_patched_honestMintBorrowRedeemStillWorks` (functionality) | PASS: mint 1,000 TAF, borrow 100 DAI, `redeemUnderlying(500 TAF)` pays exactly 500 TAF and burns the rounded-up cTAF amount; an undercollateralising redeem is still rejected |

The test deploys the attacker with CREATE2: at the fork block the test contract's first CREATE
addresses already hold code, which is also why the original `testExploit` currently stops with
`CreateCollision` in this offline harness.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `kTAF`. "Go to the fix" jumps to the line in `redeemFresh()` where the
burn is rounded up from 1 to 2 wei of cTAF.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not
whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2023-10-kTAF_exp --mt testExploit -vvvvv
```

- RPC: a **mainnet archive** endpoint is required (fork block `18,385,885`). `foundry.toml` points
  `mainnet` at an Infura URL; substitute your own archive RPC if it is rate-limited.
- Result: `[PASS] testExploit()`.

Expected tail:

```
Ran 1 test for test/kTAF_exp.sol:ContractTest
[PASS] testExploit() (gas: 17704205)
  Attacker DAI balance before exploit: 0.000000000000000000
  Attacker TAF balance before exploit: 0.000000000000000000
  Attacker DAI balance after exploit: 8187.514103413431539366
  Attacker TAF balance after exploit: 3300.000000000000000000
```

---

*References: PoC header [test/kTAF_exp.sol:7-14](test/kTAF_exp.sol#L7-L14); DeFiMon analysis
`https://defimon.xyz/attack/mainnet/0x325999373f1aae98db2d89662ff1afbe0c842736f7564d16a7b52bf5c777d3a4`;
SlowMist Hacked — `https://hacked.slowmist.io/` (Kerberus / kTAF, Ethereum, ~$8K).*
