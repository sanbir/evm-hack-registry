# Hundred Finance Exploit — ERC-667 Reentrancy in `borrow`/`redeem` (Compound fork)

> **Vulnerability classes:** vuln/reentrancy/cross-function

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | The PoC extracts ~$42,994,684 (43.0e6) USDC; the live incident drained the hUSDC market. |
| **Vulnerable contracts** | Hundred Finance cTokens (Compound fork) — hUSDC `0x243E33aa7f6787154a8E59d3C27a66db3F8818ee` and related markets `0xe4e43864…`, `0x8e15a228…`, `0x090a00a2…` on Gnosis |
| **Attacker** | `0xd041ad9aae5cf96b21c3ffcb303a0cb80779e358` (contract `0xdbf225e3d626ec31f502d435b0f72d82b08e1bdd`) |
| **Attack tx** | `0x534b84f657883ddc1b66a314e8b392feb35024afdec61dfe8e7c510cfac1a098` |
| **Chain / block / date** | Gnosis (xDai) / Sep 2022 (this PoC forks the relevant block) |
| **Bug class** | ERC-667 token-hook reentrancy — the Compound fork's `borrow`/`redeem` call `token.transfer` on a hook-bearing token (ERC-677 `onTokenTransfer`), and the cToken state isn't updated before the external call, enabling a borrow-then-repay loop that inflates borrow accounting. |

---

## TL;DR

Hundred Finance was a Compound-v2 fork whose cToken markets wrapped/interacted with ERC-677-style tokens
(`transferAndCall` / `onTokenTransfer` callbacks, notably the G-native wxDAI bridge token). The Compound
fork had not ported the upstream reentrancy fix (see `compound-protocol#141`): the `doTransferIn`/
`doTransferOut` external token transfers fire before the market's internal accounting (borrowBalance,
totalBorrows, totalReserves) is fully settled. An attacker's `onTokenTransfer` hook can re-enter
`borrow` / `redeem` / `repayBorrow` while the first call's effects are half-applied.

The classic loop this enables:

1. Supply collateral, then `borrow` the target cToken's underlying.
2. In the transfer-out callback, **repay** the borrow (or redeem collateral) — the market hasn't yet
   recorded the full borrow, so the repay redeems more than was legitimately borrowed.
3. Repeat, siphoning the market's reserves; finally swap the loot (USDC ↔ wxDAI via Curve / Uniswap).

The PoC ends with `Attacker Profit: 42994684 usdc` (42,994,684 = 42,994,684 / 1e6 ≈ $42.99M from the
forked state) after routing through the wxDAI/USDC pair (`Swap` event visible at the tail).

---

## Root cause

A **CEI violation + missing reentrancy guard** in a Compound-v2 fork, amplified by an ERC-677/ERC-777
hook-bearing underlying token. Canonical Compound's `Comptroller`/cToken had been hardened against this
(`ReentrancyGuard`); the Hundred fork omitted it, and the Gnosis wxDAI token's `transferAndCall` gave
the attacker a clean reentry surface on every `doTransferOut`.

The same class as the later Hundred Finance Sept-2022 exploit (`hUSDC`), and identical in shape to the
Agave exploit — both are unfixed Aave/Compound-fork reentrancy windows.

---

## Preconditions

- cToken markets holding the loot (hUSDC reserves).
- An ERC-677/ERC-777 underlying (wxDai) so the attacker receives `onTokenTransfer` mid-`borrow`.
- Initial collateral to seed a borrowable position.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant M as hUSDC (Compound fork cToken)
    participant T as wxDAI (ERC-677, onTokenTransfer hook)

    A->>M: mint collateral
    A->>M: borrow(usdc)
    M->>T: doTransferOut → transferAndCall(A)  (USDC/wxDai out)
    T->>A: onTokenTransfer()  ⚠️ borrow not yet recorded
    A->>M: repayBorrow / redeem (re-enter) — accounting understated
    M-->>A: more funds / collateral released
    Note over M: loop drains reserves
    A->>A: swap wxDAI → USDC (Curve/Uniswap)
```

```mermaid
flowchart TD
    B["borrow() → doTransferOut"] --> HK["onTokenTransfer hook fires (ERC-677)"]
    HK --> RE["attacker re-enters: repay/redeem<br/>borrowBalance/totalBorrows not yet updated"]
    RE --> LOOP["loop → drains market reserves"]
    LOOP --> SWAP["swap loot → USDC"]

    style HK fill:#fff3e0,stroke:#ef6c00
    style RE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style SWAP fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Port Compound's `ReentrancyGuard`** to all cToken entry points (`mint`, `redeem`, `borrow`,
   `repayBorrow`, `liquidateBorrow`, `transfer`).
2. **Apply CEI**: update `borrowBalance` / `totalBorrows` / `totalReserves` **before** `doTransferOut`.
3. **Disallow or wrap ERC-677/ERC-777 underlyings** so no external callback fires during accounting.
4. **Accounting invariants** (cash + borrows + reserves consistency) checked per-mutation.

---

## Fix

**Record the new debt before the borrowed tokens leave the market.** In the hUSDC
implementation (`CErc20Delegate`), `borrowFresh()` now writes `accountBorrows[borrower]` and
`totalBorrows` before `doTransferOut()`, and `redeemFresh()` writes `totalSupply` and
`accountTokens[redeemer]` before its transfer (Checks-Effects-Interactions). The statements are
only moved: no storage layout change, no interface change, no new modifier.

```diff
@@ redeemFresh()
         /////////////////////////
         // EFFECTS & INTERACTIONS
         // (No safe failures beyond this point)
+
+        /* We write previously calculated values into storage before the external transfer (avoids token-hook reentrancy) */
+        totalSupply = vars.totalSupplyNew;
+        accountTokens[redeemer] = vars.accountTokensNew;
 
         /*
          * We invoke doTransferOut for the redeemer and the redeemAmount.
          ...
          */
         doTransferOut(redeemer, vars.redeemAmount);
 
-        /* We write previously calculated values into storage */
-        totalSupply = vars.totalSupplyNew;
-        accountTokens[redeemer] = vars.accountTokensNew;
-
         /* We emit a Transfer event, and a Redeem event */
@@ borrowFresh()
         /////////////////////////
         // EFFECTS & INTERACTIONS
         // (No safe failures beyond this point)
+
+        /* We write the previously calculated values into storage before the external transfer (avoids token-hook reentrancy) */
+        accountBorrows[borrower].principal = vars.accountBorrowsNew;
+        accountBorrows[borrower].interestIndex = borrowIndex;
+        totalBorrows = vars.totalBorrowsNew;
 
         /*
          * We invoke doTransferOut for the borrower and the borrowAmount.
          ...
          */
         doTransferOut(borrower, borrowAmount);
-
-        /* We write the previously calculated values into storage */
-        accountBorrows[borrower].principal = vars.accountBorrowsNew;
-        accountBorrows[borrower].interestIndex = borrowIndex;
-        totalBorrows = vars.totalBorrowsNew;
 
         /* We emit a Borrow event */
```

**Why it stops the exploit.** The attack mints hUSDC with 2,117,785 flash-borrowed USDC, borrows
90% of it back, and uses the USDC transfer's ERC-677 `onTokenTransfer` hook to call
`hXDAI.borrow()` while the hUSDC debt is still unrecorded. Each market's `nonReentrant` guard
only protects its own contract, so the re-entry itself is still possible. But with the fix the
1,906,006 USDC debt is already in `accountBorrows` when the hook runs, so the Comptroller counts it
against the same collateral, `borrowAllowed()` reports insufficient liquidity and hXDAI returns an
error code without sending any XDAI. On the original code hXDAI lends 1,270,671 XDAI and the
attacker ends with a shortfall of about $1.27M; on the patched code it lends nothing and the
attacker's only debt is the fully collateralised 90% hUSDC borrow. The attacker's final USDC
balance (42,994,684 USDC) is identical in both runs: it is Curve's whole USDC side, bought by
swapping the PoC's ~79.2 billion XDAI seed (Forge's default 2^96-1 wei test-contract balance), so
it does not measure the loss.

**Provenance.** SlowMist's analysis
([Another Day, Another Reentrancy Attack](https://slowmist.medium.com/another-day-another-reentrancy-attack-5cde10bbb2b4))
names the cause: `borrowFresh()` records the debt only after the transfer, and the Gnosis bridged
tokens call `onTokenTransfer` on the receiver. No code fix from Hundred Finance itself was found
(its GitHub organisation has no protocol repository updated after the incident). The code change is upstream Compound's own reorder of `borrowFresh()` /
`redeemFresh()` ("Avoid token reentrancy attacks by writing increased borrow before external
transfer", [compound-protocol PR #152](https://github.com/compound-finance/compound-protocol/pull/152)),
ported to this Solidity 0.5 contract without the rest of that refactor. Note that the
Root cause and Remediation sections above overstate the missing guard: this cToken already has
Compound's `nonReentrant` modifier on `borrow`, `redeem`, `mint` and `repayBorrow`; the hole is
that the guard is per market and the debt is written after the transfer. The live incident was
on 15 March 2022, not September 2022.

**Verified with Foundry.** The patched source
([patch/src/CErc20Delegate.sol](patch/src/CErc20Delegate.sol)) is compiled with the on-chain
contract's exact compiler settings and etched over the hUSDC implementation
`0xfcd8570ad81e6c77b8d252bebeba62ed980bd64d` at the fork block
([patch/runtime/](patch/runtime/0xfcd8570ad81e6c77b8d252bebeba62ed980bd64d.hex)).
[test/HundredFinance_patch.sol](test/HundredFinance_patch.sol) runs the same attack against both
versions:

```bash
_shared/run_poc.sh 2022-03-HundredFinance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_reentrantBorrowLeavesBadDebt` (control, original code) | PASS: hXDAI lends 1,270,671.0894 XDAI; attacker shortfall $1,270,711.71 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: hXDAI keeps all 1,714,513.42 XDAI; attacker XDAI debt 0, shortfall 0; hUSDC debt 1,906,006.63 USDC recorded |
| `test_patched_supplyBorrowRepayRedeem` (market still works) | PASS: mint, borrow 4,000 USDC (debt and `totalBorrows` updated), over-borrow rejected, repay, redeem all USDC back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `CErc20Delegate`. "Go to the fix" jumps to the debt write in
`borrowFresh()`; the walkthrough follows the re-entrant hXDAI borrow to the Comptroller's
rejection.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-HundredFinance_exp -vvvvv
```

- RPC: Gnosis archive. `foundry.toml` uses `gnosis-mainnet.public.blastapi.io`.
- Result: `[PASS]` — `Attacker Profit: 42994684 usdc` (≈ $42.99M from the forked state).

---

*Reference: Hundred Finance ERC-667 reentrancy (compound-protocol#141), Gnosis, ~$6M live / $42.99M reproduced.*
