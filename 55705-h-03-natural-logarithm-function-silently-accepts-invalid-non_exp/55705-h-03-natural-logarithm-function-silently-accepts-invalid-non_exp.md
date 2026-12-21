# Forte Float128 `Ln.ln` silently accepts non-positive inputs (mispriced settlement / stolen collateral)

> **Vulnerability classes:** vuln/math/missing-input-validation · vuln/defi/mispricing
>
> **Reproduction:** the test deploys the REAL (byte-identical, audited-commit) `Float128` + `Ln` library and a minimal REAL consumer (`SpreadOptionVault`) that prices a cash-settled log-contract option as `notional * ln(settlePrice - strike)`. It shows an **out-of-the-money** option (a worthless position that must pay `0`) being paid `693.147180559945309417` collateral tokens — drained one-for-one from an honest writer — purely because `Ln.ln` returns `ln(|-2|) = ln(2)` instead of reverting on the invalid (negative) log input.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non.md -->

## Root cause

The natural-log entry point [`Ln.ln`](src/Ln.sol#L63-L77) extracts the mantissa with a mask that **omits the sign bit** and never checks the value's sign or zero-ness:

```solidity
function ln(packedFloat input) public pure returns (packedFloat result) {
    uint mantissa;
    int exponent;
    bool inputL;
    assembly {
        inputL := gt(and(input, MANTISSA_L_FLAG_MASK), 0)
        mantissa := and(input, MANTISSA_MASK)          // L69 - root cause: MANTISSA_SIGN_MASK (bit 240) is ignored
        exponent := sub(shr(EXPONENT_BIT, and(input, EXPONENT_MASK)), ZERO_OFFSET)
    }
    // ... (special-case for the smallest representable number) ...
    result = ln_helper(mantissa, exponent, inputL);     // proceeds unconditionally, even for input <= 0
}
```

`MANTISSA_MASK` covers bits `0..239`; the sign lives in `MANTISSA_SIGN_MASK` (bit `240`), which `ln` never reads. So for a **negative** input the function computes `ln(|input|)` (e.g. `ln(-2)` returns exactly `ln(2) = 0.69314718055994530941723212145817656807`), and for **zero** it returns a finite garbage value (`-18781.450104...`, when the true value is `-∞`). The log domain is `x > 0`; a mathematical library is expected to fail explicitly on an invalid input, but this one silently returns a plausible, wrong, real number.

The recommended fix (accepted by the Forte team) reverts when `input == 0` or when `MANTISSA_SIGN_MASK` is set.

## Why it is exploitable (the consumer path)

Any contract that trusts `ln` to police its own domain will silently misprice. `SpreadOptionVault` is a minimal, faithful example: it settles a "log-contract" option as `notional * ln(settlePrice - strike)`, which is meaningful only when the option is **in the money** (`settlePrice > strike`, so the log argument is positive). Trusting the library, the vault does **not** re-check `delta > 0`:

```solidity
packedFloat delta = settlePrice.sub(p.strike);          // NEGATIVE when out of the money
packedFloat payoffPF = p.notional.mul(Ln.ln(delta));    // ln SHOULD revert here for delta <= 0
```

Because `Ln.ln(delta)` does not revert for `delta <= 0`, an **out-of-the-money** holder (whose option is worthless and should pay `0`) is paid the **same** amount as an in-the-money holder — draining the writers' collateral.

## Exploit walkthrough (real numbers)

1. A writer backs the vault with **10,000** collateral tokens (a real ERC20).
2. **Control (in the money):** a holder with `notional = 1000`, `strike = 100` settles at `settlePrice = 102`. `delta = +2`, payoff `= 1000 * ln(2) = 693.147180559945309417` tokens — a legitimate payout.
3. **Theft (out of the money):** the attacker holds the same `notional = 1000`, `strike = 100` and settles at `settlePrice = 98`. The option is worthless and must pay `0`. But `delta = 98 - 100 = -2` (a negative `Float128`), and `Ln.ln(-2)` returns `ln(2)` — identical to the in-the-money case. The vault pays the attacker **693.147180559945309417** tokens.
4. **Harm:** the attacker's ERC20 balance rises by `693.147180559945309417` and the vault's collateral falls by exactly the same amount — a real theft from the honest writer on a position that should have paid nothing.

The test also asserts the mechanism directly: `ln(-2)` mantissa/exponent equal `ln(+2)` (proving the sign bit was discarded), and `ln(0)` returns the finite value `-18781450104493291890957123580748043517e-33` from the finding.

```mermaid
sequenceDiagram
    participant W as Writer (victim)
    participant V as SpreadOptionVault real
    participant L as Ln.ln real
    participant A as Attacker (OTM holder)
    W->>V: fund 10,000 collateral
    A->>V: open notional=1000, strike=100
    A->>V: settle at price 98 (OUT of the money)
    V->>V: delta = 98 - 100 = -2 (negative Float128)
    V->>L: ln(-2)  (should revert: log domain is x>0)
    L-->>V: returns ln(2) = 0.6931... (sign bit ignored)
    V->>A: pay notional*ln(2) = 693.1471... tokens
    Note over W,A: worthless option paid out - writer collateral drained one-for-one
```

## Fix

**Revert `Ln.ln` when the input is zero or negative.** `ln` now checks the packed
value before reading the mantissa: if the input is `0` or `MANTISSA_SIGN_MASK` is
set, it reverts with `float128: ln undefined`. Storage layout and the external
interface are unchanged. This is the fix Forte shipped
([float128 PR #37](https://github.com/Forte-Service-Company-Ltd/float128/pull/37),
[commit 6aaaca7](https://github.com/Forte-Service-Company-Ltd/float128/commit/6aaaca737fc92601e027342ec431a67819ce080d)).

```diff
     uint constant MANTISSA_MASK = 0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff;
+    uint constant MANTISSA_SIGN_MASK = 0x1000000000000000000000000000000000000000000000000000000000000;
     uint constant MANTISSA_L_FLAG_MASK = 0x2000000000000000000000000000000000000000000000000000000000000;
 ...
         assembly {
+            if or(iszero(input), and(input, MANTISSA_SIGN_MASK)) {
+                let ptr := mload(0x40) // Get free memory pointer
+                mstore(ptr, 0x08c379a000000000000000000000000000000000000000000000000000000000) // Selector for method Error(string)
+                mstore(add(ptr, 0x04), 0x20) // String offset
+                mstore(add(ptr, 0x24), 22) // Revert reason length
+                mstore(add(ptr, 0x44), "float128: ln undefined")
+                revert(ptr, 0x64) // Revert data length is 4 bytes for selector and 3 slots of 0x20 bytes
+            }
             inputL := gt(and(input, MANTISSA_L_FLAG_MASK), 0)
             mantissa := and(input, MANTISSA_MASK)
             exponent := sub(shr(EXPONENT_BIT, and(input, EXPONENT_MASK)), ZERO_OFFSET)
```

**Why it stops the exploit.** The attacker still opens notional `1000` struck at
`100` and still settles at expiry `98`. `delta` is still `-2`. `settle()` still
calls `Ln.ln(delta)`. The patched library sees the sign bit and reverts with
`float128: ln undefined`, so the call unwinds, the attacker receives `0`, and the
vault keeps its `10,000` collateral. An in-the-money settle at `102` still pays
`693147180559945309417` (`ln(2) * 1000`).

**Provenance.** Code4rena H-03 recommended reverting when the input is zero or
the sign bit is set. Forte shipped that check in PR #37. Later `main` also
rejects a zero mantissa and unnormalized floats; those extra checks are not
required for this finding and are omitted. The patched `Ln.sol` copy re-points
its two relative imports so it compiles from `patch/src/src`; those lines change
no logic. The Playground exploit copy only changes its `Ln` import so the vault
is compiled against the patched library.

**Verified with Foundry.** The patched library is
[patch/src/src/Ln.sol](patch/src/src/Ln.sol);
[test/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_patch.sol](test/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_patch.sol)
etches that runtime at `0x6c6e` and runs the same OTM settlement. The control is
the PoC's own tests.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testOtmHolderStealsWriterCollateral` (control, original code) | PASS: OTM settle pays `693147180559945309417`, same as the ITM control |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `settle` reverts with `float128: ln undefined`; attacker balance unchanged; vault still holds `10000e18` |
| `test_patched_itmSettleStillPays` (functionality) | PASS: ITM settle still pays `693147180559945309417`; `ln(2)` mantissa unchanged |
| `test_patched_nonPositiveLnReverts` (functionality) | PASS: `ln(0)` and `ln(-2)` revert; `ln(2)` still returns |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed library. "Go to the fix" stops on the new `ln` domain check that
reverts `float128: ln undefined`.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_exp -vvvvv
```

Expected result: `3 passed`. See [`test/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_exp.sol`](test/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non_exp.sol). The real audited sources — [`src/Ln.sol`](src/Ln.sol), [`src/Float128.sol`](src/Float128.sol), [`src/Types.sol`](src/Types.sol), [`lib/Uint512.sol`](lib/Uint512.sol) — are vendored **byte-identical** to the audited commit. `Ln` is a `public`-function library, so it is linked at a fixed address (`0x…6c6e`) via `foundry.toml` and `vm.etch`ed in the test. The only non-audited code is the minimal consumer under [`src/consumer/`](src/consumer/) (`MiniERC20`, `SpreadOptionVault`) that demonstrates the harm — the vulnerable `ln` on the exploit path is the real library.

## Sources

- [AuditVault finding #55705](https://github.com/Auditware/AuditVault/blob/main/findings/55705-h-03-natural-logarithm-function-silently-accepts-invalid-non.md)
- [Forte `Ln.sol` @ `4d6694f6`](https://github.com/code-423n4/2025-04-forte/blob/4d6694f68e80543885da78666e38c0dc7052d992/src/Ln.sol#L63-L77)
- [Code4rena 2025-04 Forte (Float128 Solidity library) report](https://code4rena.com/reports/2025-04-forte-float128-solidity-library)
