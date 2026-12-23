# Cork — Attacker can perform MEV by providing amountOutMin = 0 for ERC-2612 permit swaps

> **Vulnerability classes:** impact/mev/frontrun · spot-price · frontrun-exposure

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/53124-…_exp.sol](test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.md -->
<!-- date: 2024-12 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `platform/cantina` · `severity/high` · `impact/mev/frontrun` · genome: `spot-price` · `frontrun` · `frontrun-exposure`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone holding a valid user permit can submit the swap with `amountOutMin = 0`, disable slippage protection, and sandwich the victim |
| **Protocol** | Cork Protocol — `FlashSwapRouter` permit-based RA↔DS swaps |
| **Vulnerable code** | `swapRaforDs` / `swapDsforRa` accept caller-chosen `amountOutMin` after consuming the user's permit |
| **Bug class** | Slippage parameter not bound into the permit signature; third-party submission |
| **Finding** | Cantina — Cork, December 2024 · #53124 · reporter **0xDjango** |
| **Report** | [cantina_competition_cork_december2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.md) |
| **Fix** | Cork PR 280 — do not allow free `amountOutMin` on permit-initiated swaps |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. User signs an EIP-2612 permit so the router can pull RA without a prior `approve` tx.
2. Any third party can submit that permit to `swapRaforDs(..., amountOutMin, user, sig, ...)`.
3. Attacker sets `amountOutMin = 0`, frontruns by dumping into the AMM, then lands the victim swap at a ruined rate.
4. Victim loses full input RA and receives far less DS than a fair quote; attacker extracts from the dump leg.

## Diagrams

```mermaid
sequenceDiagram
  participant V as Victim
  participant A as Attacker
  participant R as FlashSwapRouter
  participant P as AMM
  V->>V: Sign permit for router
  A->>P: Frontrun dump RA
  A->>R: swapRaforDs amountOutMin=0 + permit
  R->>R: permit pulls victim RA
  R->>P: swap with minOut 0
  P-->>R: low DS out
  R-->>V: victim gets crushed quote
```

## Impact

Material value extraction from any user who issues a permit for the flash-swap router without binding a minimum output into the signed payload.

## Sources

- [AuditVault #53124](https://github.com/Auditware/AuditVault/blob/main/findings/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.md)
- [Cantina Cork Dec 2024](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf)
- Reduced FlashSwapRouter permit path from the finding quote (Cork PR 280 fixed)

## Fix

**Require the permit-swap caller to be the permit owner.** `FlashSwapRouter.swapRaforDs` now
checks `msg.sender == user` before it consumes the permit. Storage layout and the rest of the
reduction are unchanged; the other changed lines are comments that described the old caller
rule (one of them in `MockAMM.swapRaForDs`). Cork shipped the same rule by dropping the `user` argument and
binding the permit to `msg.sender`
([commit 60ae32a](https://github.com/Cork-Technology/Depeg-swap/commit/60ae32ae897d47198f5d5f3a7c8b1e03dca5193c)
for RA, [commit 6d55cca](https://github.com/Cork-Technology/Depeg-swap/commit/6d55ccab2073d4d91dbcc557c64b96544f9189f2)
for DS, both in [PR 280](https://github.com/Cork-Technology/Depeg-swap/pull/280)).

```diff
-    /// @dev Faithful reduction of swapRaforDs with permit: any caller may
-    ///      submit a valid user permit + arbitrary amountOutMin.
+    /// @dev Reduction of swapRaforDs with permit. Patched: only the permit owner
+    ///      may submit it, so only the owner chooses amountOutMin.
     function swapRaforDs(
         uint256 amount,
         uint256 amountOutMin,
         address user,
         bytes calldata rawRaPermitSig,
         uint256 deadline
     ) external returns (uint256 amountOut) {
-        // Permit pulls allowance from user to this router.
+        require(msg.sender == user, "not permit owner"); // FIX: only the permit owner may submit
         ra.permit(user, address(this), amount, deadline, rawRaPermitSig);
         ra.transferFrom(user, address(this), amount);
         ra.approve(address(amm), amount);
-        // Swap; amountOutMin is the ATTACKER's parameter (not signed).
+        // Swap; amountOutMin is the permit owner's own parameter.
         amountOut = amm.swapRaForDs(amount, amountOutMin);
-        // Send DS to the user (victim receives whatever the manipulated pool gave).
+        // Send DS to the user (the permit owner, who set its own amountOutMin).
         ds.transfer(user, amountOut);
     }
```

**Why it stops the exploit.** The attack needs a third party to submit the victim's permit
with `amountOutMin = 0` after dumping 50 RA. On the original router that swap clears and the
victim receives 4.166 DS against a fair quote of 9.090 DS. With the fix the Attacker is not
the permit owner, so `swapRaforDs` reverts with `not permit owner`. The revert propagates
through `manipulateAndSwap` and `run()`, so the dump is undone with it: after the transaction the
victim still has 10 RA, the pool is back at 100/100, and the attacker holds no DS.
The permit owner can still swap and still set `amountOutMin`.

**Provenance.** Cantina recommended not allowing `amountOutMin` when any party can submit a
permit swap. Cork instead required the caller to be the permit owner and kept `amountOutMin`.
The Key info "Fix" row above describes the auditor's recommendation; the shipped change is
the caller check. This reduction keeps the `user` parameter so the PoC's Attacker still
compiles against the same selector, and adds `require(msg.sender == user)`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.sol](patch/src/test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.sol);
[test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all_patch.sol](test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: victim RA taken; DS out 4.166 vs fair 9.090 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not permit owner`; victim keeps 10 RA, pool stays 100/100 |
| `test_patched_ownerPermitSwapStillWorks` (functionality) | PASS: owner receives the fair 9.090 DS; a min above the quote still reverts `InsufficientOutputAmount` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the added `require` on line 158
of `FlashSwapRouter.swapRaforDs`. At that step the dump has already run (pool 150 RA / 66.67 DS,
Attacker 33.33 DS); the `require` fails and the whole transaction reverts, dump included.
