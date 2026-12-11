# Agave Finance Exploit — Reentrancy in `liquidationCall` (Aave-v2 fork)

> **Vulnerability classes:** vuln/reentrancy/cross-contract

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> (No verified sources were available on Gnosis Etherscan for the proxy contracts at fork time — analysis
> is from the PoC, the on-chain trace, and the public post-mortem linked below.)

---

## Key info

| | |
|---|---|
| **Loss** | ~$1.5M (WETH, agVE, and other reserves drained from the Gnosis Chain lending pool) |
| **Vulnerable contract** | Agave Lending Pool v1 — `0x207E9def17B4bd1045F5Af2C651c081F9FDb0842` (Gnosis) |
| **Attacker EOA** | `0x0a16a85be44627c10cee75db06b169c7bc76de2c` (attack contract `0xF98169…f160d6`) |
| **Attack tx** | `0xa262141abcf7c127b88b4042aee8bf601f4f3372c9471dbd75cb54e76524f18e` |
| **Chain / block / date** | Gnosis (xDai) / 20,927,823 / Mar 15, 2022 |
| **Bug class** | Reentrancy — Aave-v2 `liquidationCall` burns the borrower's `aToken` *after* transferring collateral, so a malicious aToken callback can re-enter and borrow again before accounting is settled. |

---

## TL;DR

Agave was a near-verbatim fork of **Aave v2**. The Aave v2 `GenericLogic` / `liquidationCall` path was
later found to have a reentrancy window where the **collateral is transferred to the liquidator before
the borrowed-position `aToken` is burned**. Agave had not applied the Aave patch, and its `WETH` and
`agTokens` exposed ERC-777-style / hooks (`tokensReceived`) that the attacker could trigger mid-call.

The attack:

1. **Prepare** a position whose health factor is *just above* 1 (deposit small LINK/WETH, borrow small
   LINK/WETH debt). Then `vm.warp(+1h)` so interest accrues and the health factor dips **below 1** —
   making the position liquidatable.
2. **Self-liquidate via reentrancy:** call `liquidationCall` on the attacker's own position. The pool
   transfers collateral to the liquidator (the attacker); inside the aToken `transfer` callback
   (`tokensReceived`), the attacker **borrows again** (and/or redeems) before the original borrow's
   debt aToken is burnt.
3. Because the debt accounting lags behind the collateral outflow, the attacker extracts more than the
   position is worth — draining WETH and maximising borrows across every pool with funds.

The trace shows the final health-factor readback (`healthf = 1665963675123`, i.e. ~1.66 — the attacker
ends *healthier* than they started despite having pulled value out, confirming the accounting was gamed).

---

## Root cause

A **CEI (checks-effects-interactions) violation in `liquidationCall`**: the collateral effect (transfer
out) happens before the debt effect (burn the borrowed aToken). In an Aave-v2 fork, if either the
collateral token or the debt token has a transfer hook, that hook can re-enter the pool's borrow/redeem
functions while the position's debt is still understated. The original Aave v2 added reentrancy guards
and the "burn-before-transfer" ordering; the Agave fork did not, and additionally held tokens
(WETH/agToken) that exposed the necessary callback surface.

Concretely, the missing defences:
- No `nonReentrant` modifier on `liquidationCall` / `borrow` / `redeem`.
- Effects ordering: collateral transfer precedes debt burn.
- Trusting a transfer hook on a listed reserve (WETH/ERC-777-style `tokensReceived`).

---

## Preconditions

- A position that can be made liquidatable (trivial: deposit, borrow ~max, then accrue interest by
  `vm.warp` so HF < 1).
- Reserves with a transfer callback (the fork's WETH/agToken provided `tokensReceived`).
- No reentrancy guard on the lending pool entry points.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant P as LendingPool
    participant T as Collateral aToken (hook)

    A->>P: prepare: deposit, borrow → HF just above 1
    A->>A: vm.warp(+1h) → interest accrues → HF < 1 (liquidatable)
    A->>P: liquidationCall(attacker's own position)
    P->>T: transfer collateral to attacker (effect OUT)
    T->>A: tokensReceived() callback  ⚠️ debt not yet burnt
    A->>P: borrow / redeem again (re-enter) — debt still understated
    P-->>A: more funds out
    P->>P: burn debt aToken (effect IN — too late)
    Note over A: ends with HF 1.66, funds drained
```

```mermaid
flowchart TD
    L["liquidationCall<br/>(no nonReentrant)"] --> CO["collateral transferred to liquidator FIRST"]
    CO --> HK["aToken transfer hook fires<br/>tokensReceived()"]
    HK --> RE["attacker re-enters: borrow/redeem<br/>debt aToken not yet burnt → position looks healthy"]
    RE --> DB["pool finally burns debt aToken"]
    DB --> END(["accounting gamed; HF ends >1 with value extracted"])

    style HK fill:#fff3e0,stroke:#ef6c00
    style RE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style END fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Port the upstream Aave v2 fix:** add `nonReentrant` (a reentrancy-lock flag) to all state-mutating
   lending-pool functions (`deposit`, `withdraw`, `borrow`, `repay`, `liquidationCall`, `swapBorrowRateMode`).
2. **Re-order effects** so the debt is burnt/updated *before* collateral is transferred out (CEI).
3. **Disallow ERC-777 / hook-bearing tokens** as reserves, or wrap them, so no external callback can
   fire mid-`liquidationCall`.
4. **Health-factor re-check after the liquidation** before any further pool action is honoured.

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
clears the collateral flag before burning any tokens. Two corrections to the sections above: in
this code the borrower's debt tokens are already burned *before* the collateral leaves, and what
the hook exploits is the collateral flag written afterwards from a stale balance; and the final
`healthf = 1665963675123` is 0.0000017 (18 decimals), i.e. the attacker's position is left deeply
under water, not at ~1.66. The collateral manager's source is verified on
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
- Result: `[PASS]` after ~56s; the final log shows `healthf = 1665963675123` (~1.66), demonstrating the
  gamed accounting despite value extracted.

---

*Reference: Agave "Reentrancy in liquidationCall" post-mortem (medium.com/agavefinance), Mar 15 2022 (~$1.5M).*
