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

**Hash launchpadLp and feeDistributor into the pairFor salt, as the factory does.** `pairFor` now
builds the CREATE2 salt from `token0`, `token1`, `launchpadLp` and `feeDistributor`, the four
values `GTELaunchpadV2PairFactory.createPair` hashes for pairs the launchpad creates. One code line
and its comment change; the storage layout and the interface are as before.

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
```

**Why it stops the exploit.** The harm needs `graduate` to fall back to a `pairFor` address with no
code after `createPair` reverts with `PAIR_EXISTS`. With the fix, `pairFor` returns the address the
factory deployed the pair at (`0x4d9b5E638b0d4C4880091EF1294781c36cf5C497` in the test), so the
run's check that the prediction differs from the real pair (`require(wrongPredicted != realPair)`)
reverts with `addresses unexpectedly match` and the run is rolled back. In the same state,
`graduate(TOKEN)` then succeeds through the existing pair: `graduated[TOKEN]` is `true` and
`graduationReverted` stays `false`.

**Provenance.** Code4rena's recommendation for H-08: refactor `Launchpad::pairFor` so it returns the
address the factory uses. The published report shows no sponsor fix commit, and GTE's contracts are
not public beyond the audit repository, so the patch implements the recommendation directly: the
factory's `launchpadLp` and `launchpadFeeDistributor` (held by the reduced `Launchpad` as
`launchpadLp` and `feeDistributor`) go into the salt. One limit: the factory salts a pair created by
any caller other than the launchpad with zero addresses, so such a pair sits at a different address
and still occupies `getPair`. Matching the salt does not cover that case; it needs a change on the
factory side.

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
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `addresses unexpectedly match`; prediction = factory pair = `0x4d9b5E638b0d4C4880091EF1294781c36cf5C497`; `graduate(TOKEN)` then succeeds |
| `test_patched_predictionMatchesPairCreatedByLaunchpad` (functionality) | PASS: with no pair yet, `graduate` creates it at the address `pairFor` predicted, carrying the LP and distributor; prediction is the same for either token order |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Launchpad. "Go to the fix" stops on the salt that now includes
`launchpadLp` and `feeDistributor`.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64856-h-08-create2-address-of-the-uniswap-pair-used-by-launchpad-d.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/Launchpad.sol#L569-L587
