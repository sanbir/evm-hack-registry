# Agave Finance Exploit — A Liquidation Switched Off the Collateral That the Attacker Had Just Deposited

> **Vulnerability classes:** vuln/reentrancy/cross-function · vuln/logic/incorrect-order-of-operations · vuln/logic/liquidation-logic

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> The source of the liquidation code is verified on Sourcify, not on Gnosisscan; a copy is in
> [patch/verified](patch/verified/).

---

## Key info

| | |
|---|---|
| **Loss** | ~$1.5M (WETH, agVE, and other reserves drained from the Gnosis Chain lending pool) |
| **Vulnerable contract** | `LendingPoolCollateralManager` — `0x85b79018c781b499f2878bee14e4e8b5db31ac61`; the Agave lending pool `0x207E9def17B4bd1045F5Af2C651c081F9FDb0842` runs its `liquidationCall()` (Gnosis) |
| **Attacker EOA** | `0x0a16a85be44627c10cee75db06b169c7bc76de2c` (attack contract `0xF98169…f160d6`) |
| **Attack tx** | `0xa262141abcf7c127b88b4042aee8bf601f4f3372c9471dbd75cb54e76524f18e` |
| **Chain / block / date** | Gnosis (xDai) / 21,120,283 / Mar 15, 2022 |
| **Bug class** | Reentrancy — `liquidationCall` pays out the collateral first and switches off its collateral flag afterwards, based on an old balance. The attacker makes a new deposit in between, and the late write switches that one off too |

---

## TL;DR

Agave was a fork of **Aave v2** on Gnosis Chain. For each user, the pool stores one flag per token: "this deposit is collateral".
When a liquidation takes a user's **whole** deposit of a token, `liquidationCall()` switches the flag off. That is correct, but it
happens **too late**: first the pool sends the collateral out, and only then it writes the flag. It also decides with the balance
that it read at the start.

WETH on Gnosis is a bridged token that calls the receiver on every transfer (`onTokenTransfer`). So the attacker's
contract could act between these two steps:

1. The attacker prepares a tiny position: 1 wei of WETH as collateral, 1 wei of WETH as debt, and a small LINK position. One hour of interest
   makes it liquidatable.
2. They liquidate **themselves**. The pool takes the 1 wei of WETH, which is their whole WETH deposit, and sends it to them.
3. The WETH transfer calls the attacker's contract. In this call they deposit **2,728.93 WETH** from a flash loan and
   borrow almost everything in six reserves against it. The pool checks these loans, and at that moment they are covered.
4. The liquidation goes on. It still thinks that the user has only the 1 wei which it has just taken. So it **switches WETH off as
   collateral**, although 2,728.93 WETH are now there ([output.txt:2201](output.txt)).
5. The attacker withdraws the 2,728.93 WETH. The pool doesn't check the loans, because this deposit isn't collateral any more
   ([output.txt:2299](output.txt)).

They kept 243,667.63 USDC, 348,135.69 WXDAI, 8,408.68 GNO, 24,587.24 LINK, 16.79 WBTC and 577.02 WETH of loans. The debt stayed
behind with a health factor of **0.0000017** ([output.txt:26](output.txt)).

---

## Root cause

This is the end of the liquidation in the order in which Agave ran it:

```solidity
vars.userCollateralBalance = vars.collateralAtoken.balanceOf(user);     // 1. read at the start: 1 wei
...
IVariableDebtToken(debtReserve.variableDebtTokenAddress).burn(...);     // 2. the debt is already burned here
...
vars.collateralAtoken.burn(user, msg.sender, vars.maxCollateralToLiquidate, ...);  // 3. ⚠️ sends WETH, calls the receiver

// If the collateral being liquidated is equal to the user balance,
// we set the currency as not being used as collateral anymore
if (vars.maxCollateralToLiquidate == vars.userCollateralBalance) {      // 4. ⚠️ 1 == 1, but the balance is now 2,728.93 WETH
  userConfig.setUsingAsCollateral(collateralReserve.id, false);
  emit ReserveUsedAsCollateralDisabled(collateralAsset, user);
}
```
([LendingPoolCollateralManager.sol:120, 165-184, 211-217, 220-225](patch/verified/contracts/protocol/lendingpool/LendingPoolCollateralManager.sol#L120))

Step 4 needs two things to be true: the balance from step 1 is still the current one, and nobody has touched the flag since. The
transfer in step 3 gives control to the receiver, so neither is guaranteed.

Why is a switched-off flag worth so much? Because `withdraw()` trusts it:

```solidity
if (!userConfig.isBorrowingAny() || !userConfig.isUsingAsCollateral(reservesData[asset].id)) {
  return true;      // this deposit covers no loan, so it can leave without a health-factor check
}
```
([GenericLogic.sol:65-67](patch/verified/contracts/protocol/libraries/logic/GenericLogic.sol#L65-L67))

**What is not the cause.** The debt is burned *before* the collateral leaves ([output.txt:833](output.txt), then
[:897](output.txt)), so the pool doesn't see a debt that is too low. The loans inside the call are also not free:
the pool checks them against the new deposit, and they pass honestly. The mistake is only that this
deposit stops counting afterwards.

Two more things made the attack possible: the lending pool had no reentrancy lock, and it listed tokens that call their receiver.

---

## Preconditions

- **A position that can be liquidated.** This is easy: deposit a little, borrow almost the limit and wait for the interest. The PoC waits 1 hour.
- **The liquidation takes the whole WETH deposit.** This is why it is only 1 wei.
- **A token with a transfer callback.** The bridged WETH calls `onTokenTransfer` on the receiver ([output.txt:909](output.txt)).
- **A large amount of WETH for a moment.** The attacker used a flash loan of 2,728.93 WETH. The PoC mints this amount and then sends the loan and its
  0.3% fee away.

### The loans inside the callback

| Token | Borrowed | Trace |
|---|---:|---|
| USDC | 243,667.634985 | [output.txt:1137](output.txt) |
| GNO | 8,408.675281 | [output.txt:1326](output.txt) |
| LINK | 24,587.242100 | [output.txt:1539](output.txt) |
| WBTC | 16.78601870 | [output.txt:1749](output.txt) |
| WXDAI | 348,135.691712 | [output.txt:1966](output.txt) |
| WETH | 577.021496 | [output.txt:2180](output.txt) |

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker contract
    participant P as Agave pool
    participant W as Bridged WETH

    Note over A,P: Position: 1 wei WETH as collateral,<br/>health factor just below 1
    A->>P: liquidationCall(own position)
    P->>P: read the WETH deposit: 1 wei
    P->>P: burn the debt (1 wei)
    P->>W: send the collateral (1 wei)
    W->>A: onTokenTransfer()
    rect rgb(255,235,238)
    A->>P: deposit 2,728.93 WETH (flag: ON)
    A->>P: borrow six reserves
    Note over P: loans are covered, health factor 1.078
    end
    P->>P: 1 wei taken == 1 wei read before,<br/>so WETH flag: OFF
    A->>P: withdraw 2,728.93 WETH
    Note over P: flag is OFF, so no health check
    P-->>A: 2,728.93 WETH
    Note over A,P: The loans stay, almost nothing covers them
```

```mermaid
flowchart TD
    R["Read the deposit: 1 wei"] --> B["Burn the debt"]
    B --> S["Send 1 wei of WETH to the liquidator"]
    S --> H["The token calls the attacker:<br/>new deposit of 2,728.93 WETH, new loans"]
    H --> F{"Taken amount == balance<br/>that was read at the start?"}
    F -- "yes: 1 == 1 (old value)" --> X["WETH no longer counts as collateral"]
    X --> W(["2,728.93 WETH can leave<br/>without a health check"])

    style H fill:#fff3e0,stroke:#ef6c00
    style X fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#ffcdd2,stroke:#c62828
```

---

## Remediation

1. **Write the flag before the token leaves.** This is the fix below, and Agave made the same change after the hack.
2. **Add a reentrancy lock** to `deposit`, `withdraw`, `borrow`, `repay` and `liquidationCall`. The nested deposit and the
   loans would then revert.
3. **Don't make decisions with values from before an external call.** Read the balance again after the call, or do all writes first.
4. **Be careful with tokens that call their receiver** (ERC-677, ERC-777). Aave v2 was built for tokens that don't do this.

---

## Fix

**Clear the seized collateral's flag before handing the collateral to the liquidator.** In
`LendingPoolCollateralManager.liquidationCall()` the block that switches off a fully seized
collateral (`setUsingAsCollateral(id, false)`) moves from after the aToken `burn` /
`transferOnLiquidation` to just before it. That is the only change: the check itself, the storage
layout and the interface stay the same. This is the fix Agave committed after the hack
([Agave-DAO/protocol-v2@3192279](https://github.com/Agave-DAO/protocol-v2/commit/31922797ba110ddb3e908936b940b40221b7e190),
"CollateralManager CEF fix following the hack on 15th of march"); the patched file is
byte-identical to the file at that commit.

```diff
     debtReserve.updateInterestRates(
       debtAsset,
       debtReserve.aTokenAddress,
       vars.actualDebtToLiquidate,
       0
     );
+
+    // If the collateral being liquidated is equal to the user balance,
+    // we set the currency as not being used as collateral anymore
+    if (vars.maxCollateralToLiquidate == vars.userCollateralBalance) {
+      userConfig.setUsingAsCollateral(collateralReserve.id, false);
+      emit ReserveUsedAsCollateralDisabled(collateralAsset, user);
+    }
 
     if (receiveAToken) {
       vars.liquidatorPreviousATokenBalance = IERC20(vars.collateralAtoken).balanceOf(msg.sender);
 ...
       // Burn the equivalent amount of aToken, sending the underlying to the liquidator
       vars.collateralAtoken.burn(
         user,
         msg.sender,
         vars.maxCollateralToLiquidate,
         collateralReserve.liquidityIndex
       );
     }
 
-    // If the collateral being liquidated is equal to the user balance,
-    // we set the currency as not being used as collateral anymore
-    if (vars.maxCollateralToLiquidate == vars.userCollateralBalance) {
-      userConfig.setUsingAsCollateral(collateralReserve.id, false);
-      emit ReserveUsedAsCollateralDisabled(collateralAsset, user);
-    }
-
     // Transfers the debt asset being repaid to the aToken, where the liquidity is kept
     IERC20(debtAsset).safeTransferFrom(
```

**Why it stops the exploit.** The attacker liquidates its own 1 wei of WETH collateral.
`liquidationCall` records that balance (`userCollateralBalance` = 1), burns the aWETH and sends
the 1 wei of WETH to the attacker, and the bridged WETH calls the attacker's `onTokenTransfer`.
Inside the hook the attacker deposits 2,728.93 flash WETH (a first deposit, so WETH is switched
on as collateral again) and borrows every reserve against it. On the original code the hook then
returns, `liquidationCall` compares the stale 1 wei with the 1 wei it seized and switches WETH
off as collateral, now covering the fresh 2,728.93 WETH deposit. With WETH no longer counted,
`withdraw()` skips the health-factor check and the attacker takes the deposit back, keeping
243,667.63 USDC, 348,135.69 WXDAI and the rest of the borrows and leaving a health factor of
0.0000017. With the patch the flag is cleared before the burn, so the hook's deposit switches it
back on and nothing switches it off afterwards. The deposit keeps backing the borrows (health
factor 1.078), and the PoC's withdrawal of it reverts in the pool's health-factor check
(`GenericLogic.balanceDecreaseAllowed`: `SafeMath: subtraction overflow` for the full amount,
`VL_TRANSFER_NOT_ALLOWED` = `6` for half of it). The attack transaction reverts and every reserve
keeps its liquidity (243,667.63 USDC, 348,135.69 WXDAI, …).

**Provenance.** Agave's own fix commit, adopted for the collateral manager only. The same commit
touches `LendingPool.sol` (revision constant, one space) and adds compiler metadata files; those
are unrelated to the bug and not adopted. The patch was committed but apparently never deployed:
the addresses provider still returns the same collateral manager. The
[post-mortem](https://medium.com/agavefinance/agave-exploit-reentrancy-in-liquidation-call-51ae407bc56)
names the order of operations in `liquidationCall` as the cause; Aave v3's `LiquidationLogic` also
clears the collateral flag before burning any tokens. The collateral manager's source is verified on
[Sourcify](https://sourcify.dev/server/v2/contract/100/0x85b79018c781b499f2878bee14e4e8b5db31ac61)
(not on Gnosisscan).

**Verified with Foundry.** The pool delegatecalls `liquidationCall` into the
`LendingPoolCollateralManager` at `0x85b79018c781b499f2878bee14e4e8b5db31ac61`.
[patch/build-runtime.py](patch/build-runtime.py) recompiles the verified sources
([patch/verified/](patch/verified/), solc 0.6.12, 200 runs), checks they reproduce the deployed
runtime byte for byte, and compiles
[patch/src/contracts/protocol/lendingpool/LendingPoolCollateralManager.sol](patch/src/contracts/protocol/lendingpool/LendingPoolCollateralManager.sol)
into [patch/runtime/0x85b79018c781b499f2878bee14e4e8b5db31ac61.hex](patch/runtime/0x85b79018c781b499f2878bee14e4e8b5db31ac61.hex),
which [test/Agave_patch.sol](test/Agave_patch.sol) etches before running the same attack:

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2022-03-Agave_exp --match-path test/Agave_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_reentrantLiquidationDrainsReserves` (control, original code) | PASS: 243,667.634985 USDC and 348,135.69 WXDAI taken, the USDC/GNO/LINK/WBTC/WXDAI reserves left with ≤ 1 wei, the WETH deposit withdrawn again, health factor 0.0000017 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `SafeMath: subtraction overflow` in the withdraw's health-factor check; all six reserves unchanged (243,667.634986 USDC, 348,135.69 WXDAI, …), attacker holds 0 USDC/GNO/WBTC/WXDAI |
| `test_patched_reentrantDepositStaysCollateral` (root cause) | PASS: attack without the final withdrawal: the hook's WETH deposit stays enabled as collateral, health factor 1.078, and withdrawing all or half of it reverts |
| `test_patched_honestLiquidationStillWorks` (functionality) | PASS: an EOA liquidates the same position: 1 wei of WETH debt repaid, 1 wei of WETH collateral paid out, the fully seized WETH is switched off as collateral, LINK stays on |

The EVM Playground above has no **Patched** mode for this hack: the collateral manager's source is
verified only on Sourcify, not on the explorer the Playground uses, so it has no source view to
show and recompile.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Agave_exp -vvvvv
```

- RPC: Gnosis archive (the fork block). `foundry.toml` uses `gnosis-mainnet.public.blastapi.io`.
- Result: `[PASS]` after ~56s; the final log shows `healthf: 0.000001665963675123`. The loans stay in the pool with
  almost no collateral behind them.

---

*Reference: Agave "Reentrancy in liquidationCall" post-mortem (medium.com/agavefinance), Mar 15 2022 (~$1.5M).*
