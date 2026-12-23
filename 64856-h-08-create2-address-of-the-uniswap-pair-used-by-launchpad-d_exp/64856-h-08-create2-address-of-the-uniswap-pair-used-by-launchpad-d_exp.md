# GTE — Launchpad pairFor CREATE2 salt mismatches factory

> **Vulnerability classes:** wrong-condition · permanent · fot-slippage

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d_exp.sol](test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `wrong-condition` · `permanent`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — graduation / endRewards stuck when pair pre-exists |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `Launchpad.pairFor` salt |
| **Bug class** | CREATE2 salt mismatch |
| **Finding** | Code4rena 2025-08 GTE · #64856 · H-08 · codegpt |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Factory salt = `keccak(token0, token1, launchpadLp, feeDistributor)`.
2. `pairFor` salt = `keccak(token0, token1)` only.
3. If `createPair` already exists, try/catch leaves the wrong predicted address.
4. HARM: graduation reverts forever against an empty address.

---

## The vulnerable code

```solidity
// @> VULN: salt omits launchpadLp + launchpadFeeDistributor
keccak256(abi.encodePacked(token0, token1))
```

**Fix:** match factory salt exactly.

---

## Root cause

Two different CREATE2 address formulas for the same pair.

---

## Preconditions

- Pair already created via factory before graduation path runs.

---

## Attack walkthrough

1. Pre-create the real factory pair.
2. Trigger graduation; `createPair` reverts PAIR_EXISTS.
3. Code keeps wrong `pairFor` address with no code → revert.

---

## Diagrams

```mermaid
flowchart TD
  F["Factory CREATE2 with full salt"] --> R["Real pair contract"]
  P["pairFor with short salt"] --> W["Wrong empty address"]
  G["graduate try/catch"] --> W
  W --> S["Stuck bonding state"]
```

---

## Impact

Permanent inability to graduate (and endRewards failures) for that token pair.

---

## Fix

**Take the existing pair from the factory's registry, and match the factory's salt in pairFor.**
When `createPair` reverts with `PAIR_EXISTS`, `graduate` now reads the pair from
`uniV2Factory.getPair`, so it uses the pair the factory registered, whoever created it and whatever
salt it got. `pairFor` also hashes `launchpadLp` and `feeDistributor` into the CREATE2 salt, as
`GTELaunchpadV2PairFactory.createPair` does for pairs the launchpad creates, so a prediction made
before graduation is where the launchpad's own `createPair` deploys. Two code lines and their
comments change; line numbers, the storage layout and the interface are as before.

```diff
     function pairFor(address factory, address tokenA, address tokenB) internal view returns (address pair) {
         (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
-        // @> VULN: salt omits launchpadLp + launchpadFeeDistributor used by factory
+        // FIX: salt = (token0, token1, launchpadLp, feeDistributor), the same as the factory
         pair = address(
             uint160(
                 uint256(
@@
                         abi.encodePacked(
                             hex"ff",
                             factory,
-                            keccak256(abi.encodePacked(token0, token1)),
+                            keccak256(abi.encodePacked(token0, token1, launchpadLp, feeDistributor)),
                             uniV2InitCodeHash // init code hash
                         )
                     )
                 )
             )
         );
-        // FIX: include launchpadLp + feeDistributor in the salt, matching the factory
+        // the prediction is the address of a pair the launchpad itself creates
     }
@@
         try uniV2Factory.createPair(token, quote) returns (address p) {
             pair = p;
         } catch {
-            // Do nothing, pair exists — pair stays as wrong pairFor prediction
+            pair = uniV2Factory.getPair(token, quote); // FIX: use the pair the factory registered
         }
```

**Why it stops the exploit.** The harm needs `graduate` to keep a computed address with no code
after `createPair` reverts with `PAIR_EXISTS`. With the fix the catch branch replaces that address
with the factory's `getPair` entry, which is the live pair for any creator: in the patch test a user
creates the pair first (the factory salts it with zero addresses, so the `pairFor` prediction is
still an empty address), and `graduate(TOKEN)` completes through the user's pair. In the PoC's own
run the `Exploit` created the pair as the factory's launchpad, so the salted `pairFor` already
returns that pair; the run's check that the prediction differs from the real pair
(`require(wrongPredicted != realPair)`) reverts with `addresses unexpectedly match`, and in the same
state `graduate(TOKEN)` succeeds: `graduated[TOKEN]` is `true`, `graduationReverted` stays `false`.

**Provenance.** Code4rena's recommendation for H-08: refactor `Launchpad::pairFor` so it returns the
address the factory uses. The published report shows no sponsor fix commit, and GTE's contracts are
not public beyond the audit repository, so the patch implements the recommendation itself. The
factory at the audited commit salts a pair with `launchpadLp` and `launchpadFeeDistributor` only
when the launchpad calls `createPair`, and with zero addresses for any other caller, which is the
finding's precondition. A salt change alone therefore does not reach a pair a user created; the
catch branch reads the factory's registry for that case, and the salt change keeps the prediction
right for the pair the launchpad creates. In the full `Launchpad`, `endRewards` also passes the
`pairFor` address on; it needs the same `getPair` lookup. `endRewards` is not part of this reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.sol](patch/src/test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.sol);
[test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d_patch.sol](test/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `createPair` reverts with `PAIR_EXISTS`, `graduate` reverts with `graduation: pair is not a contract (wrong CREATE2)`; `stuck` is `true`, the prediction differs from the real pair |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `addresses unexpectedly match`; prediction = factory pair = `0xb03B480F41Dc2372Ec327b34e36f2B835A76e91b`; `graduate(TOKEN)` then succeeds |
| `test_patched_graduatesWhenOutsiderPrecreatedPair` (the finding's precondition) | PASS: a user creates the pair (`0x055dDd0e24c2BF0dde624732Ec9fde5fFE5904cA`, zero-salted, not the `pairFor` address); `graduate(TOKEN)` succeeds through it and no second pair is created |
| `test_patched_predictionMatchesPairCreatedByLaunchpad` (functionality) | PASS: with no pair yet, `graduate` creates it at the address `pairFor` predicted, carrying the LP and distributor; prediction is the same for either token order |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Launchpad. "Go to the fix" stops on the salt that now includes
`launchpadLp` and `feeDistributor`; this run never reaches the `getPair` line because the pair was
created by the launchpad.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/Launchpad.sol#L569-L587
