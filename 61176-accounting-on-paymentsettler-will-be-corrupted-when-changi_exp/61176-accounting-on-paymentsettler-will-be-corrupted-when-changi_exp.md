# Remora Pledge: `changeStablecoin` swaps the payment token's decimals without rescaling raw-unit accounting

> **Vulnerability classes:** decimal-mismatch, token-decimal-normalization, accounting-corruption
> **Reproduction:** faithful minimal reproduction — the vulnerable `PaymentSettler` accounting is reproduced VERBATIM (root-cause line marked `@>`), deployed locally, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61176-accounting-on-paymentsettler-will-be-corrupted-when-changing.md -->
<!-- date: 2025-07 -->

## Root cause

`PaymentSettler` keeps its fee/payout accounting in **raw units of the currently-active stablecoin**. The operator can swap that stablecoin for another one — and the replacement may use a **different number of decimals** — but `changeStablecoin` only rewrites the token address. Every accrued raw amount is left untouched, so its decimal *meaning* silently changes.

```solidity
/// @notice Swap the stablecoin used to process payments.
///         VULNERABLE: `accruedFees` (and every other raw-unit accounting
///         field) is left untouched, so its decimal interpretation silently
///         changes when `newStablecoin` has different decimals.
function changeStablecoin(address newStablecoin) external {
    stablecoin = newStablecoin; // @> accounting NOT rescaled to new stablecoin's decimals
}
```

The stored number never changes; only the divisor used to read it does. `100e6` (100 USD accrued while the stablecoin had 6 decimals) is later normalized against an 8-decimal token:

```solidity
function accruedFeesUsd18() external view returns (uint256) {
    uint8 d = MiniToken(stablecoin).decimals();      // now 8, not 6
    return accruedFees * 1e18 / (10 ** d);           // 100e6 * 1e18 / 1e8 == 1e18 == $1
}
```

$100 of accrued fees is now read as $1.

## Why it's exploitable here

- **Attacker/operator-controlled input:** the replacement stablecoin address is supplied to `changeStablecoin`; its `decimals()` is whatever that token reports (6 for USDC/USDT, 8 for others).
- **No guard, no migration:** the function performs zero decimal reconciliation — no check that old and new decimals match, no rescale of the existing balances.
- **The protocol funds the loss:** the corruption is silent and one-directional. Booked fees/payouts are reinterpreted, so the value the system believes it owes or holds diverges from the true value — a regression newly introduced when `PaymentSettler` was added (the prior version normalized decimals correctly).
- **Systemic reach:** every raw-unit accounting field tied to the active stablecoin (not just `accruedFees`) is corrupted by the same single swap.

## Attack path

```mermaid
flowchart TD
    A["Operator swaps payment stablecoin: changeStablecoin(usdc8)"] --> B["PaymentSettler rewrites stablecoin address only"]
    B --> C["accruedFees stays 100e6 — never rescaled from 6 to 8 decimals"]
    C --> D["accruedFeesUsd18() reads new token decimals = 8"]
    D --> E["100e6 normalized against 1e8 yields 1 USD instead of 100 USD"]
    E --> F["99 USD of accrued fees silently vanish from the books"]
```

## Marked-line walkthrough (Playground)

1. **Line 76** — `accruedFeesUsd18()` reads `MiniToken(stablecoin).decimals()`; after `changeStablecoin` swapped in the 8-decimal token, this returns `8` instead of the `6` under which the fees were booked.
2. **Line 77 (VULN)** — the raw accrual `accruedFees` (`100e6`, worth $100 at 6 decimals) is normalized against the wrong decimals — `100e6 * 1e18 / 1e8 == 1e18` — yielding ~$1. A silent $99 corruption, caused by `changeStablecoin` (line 70) never rescaling the stored accounting.

## PoC

```bash
cd 61176-accounting-on-paymentsettler-will-be-corrupted-when-changi_exp
forge test -vv
```

The exploit accrues 100 USD of fees at 6 decimals (`correctUsd18 == 100e18`), swaps to an 8-decimal stablecoin, and re-reads the balance as `corruptedUsd18 == 1e18` — minting the `99e18` divergence (`$99` of `CORRUPT-USD`) to the corruption probe; the `PaymentSettlerFixed` control rescales on swap and re-reads the full `100e18`, so its error is `0`. Served at `/hacks/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi/`.

## Remediation

Do not persist accounting in the raw units of a token whose decimals can change. Normalize all internal balances to a fixed precision (e.g. 18 decimals) and convert to/from the active stablecoin's decimals only at the deposit/settlement boundary. If raw-unit storage is retained, `changeStablecoin` must rescale every accounting field from the old decimals to the new decimals atomically with the swap:

```solidity
function changeStablecoin(address newStablecoin) external {
    uint8 oldDec = MiniToken(stablecoin).decimals();
    uint8 newDec = MiniToken(newStablecoin).decimals();
    // Preserve the USD value the accounting represents across the swap.
    if (newDec > oldDec) {
        accruedFees = accruedFees * (10 ** (newDec - oldDec));
    } else if (oldDec > newDec) {
        accruedFees = accruedFees / (10 ** (oldDec - newDec));
    }
    stablecoin = newStablecoin;
}
```

With the boundary-normalization approach (store fees in 18-decimal USD, scale by the active token's decimals on transfer), no rescale is needed on swap at all — the stored value is decimal-agnostic.

## Fix

**Book fees in a fixed 18-decimal unit instead of the active stablecoin's raw units.** In the
PoC's `PaymentSettler`, `accrueFee()` converts each fee from the active stablecoin's decimals to an
18-decimal amount when it is booked, and `accruedFeesUsd18()` returns the stored value instead of
re-reading it against the current token's decimals. `changeStablecoin()` is unchanged apart from its
comment. No state variable is added, removed or retyped, the external interface is the same, and
`MiniToken`, `PaymentSettlerFixed` and the `Exploit` are byte-for-byte the vulnerable PoC.

```diff
 contract PaymentSettler {
     address public stablecoin;
-    // Accounting kept in RAW units of the CURRENTLY-active stablecoin.
+    // FIX: accounting kept in a fixed 18-decimal USD unit, independent of the active stablecoin.
     uint256 public accruedFees;
@@
     /// @notice Accrue `amount` of fees, expressed in the active stablecoin's raw units.
     function accrueFee(uint256 amount) external {
-        accruedFees += amount;
+        accruedFees += amount * 1e18 / (10 ** MiniToken(stablecoin).decimals()); // FIX: normalize at the boundary
     }
 
     /// @notice Swap the stablecoin used to process payments.
-    ///         VULNERABLE: `accruedFees` (and every other raw-unit accounting
-    ///         field) is left untouched, so its decimal interpretation silently
-    ///         changes when `newStablecoin` has different decimals.
+    ///         FIX: `accruedFees` is stored in 18-decimal USD, not in the
+    ///         stablecoin's raw units, so its meaning does not depend on the
+    ///         decimals of `newStablecoin` and nothing has to be rescaled here.
     function changeStablecoin(address newStablecoin) external {
-        stablecoin = newStablecoin; // @> accounting NOT rescaled to new stablecoin's decimals
+        stablecoin = newStablecoin; // stored accounting is decimal-agnostic: no rescale needed
     }
 
-    /// @notice Read accrued fees normalized to an 18-decimal USD value,
-    ///         using the CURRENTLY-active stablecoin's decimals.
+    /// @notice Read accrued fees as an 18-decimal USD value. The stored value
+    ///         already is one, so the active stablecoin's decimals are not read.
     function accruedFeesUsd18() external view returns (uint256) {
-        uint8 d = MiniToken(stablecoin).decimals();
-        return accruedFees * 1e18 / (10 ** d);
+        // FIX: normalized once in accrueFee, never re-read against the current token's decimals
+        return accruedFees;
     }
 }
```

**Why it stops the exploit.** The corruption needs a raw amount booked under one stablecoin's
decimals to be read back under another's: on the original code `100e6` booked at 6 decimals is
read as `100e6 * 1e18 / 1e8 = 1e18` once the 8-decimal token is active. With the fix the same
`accrueFee(100e6)` stores `100e6 * 1e18 / 1e6 = 100e18`, and that number keeps meaning 100 USD
whatever token is active. In the patched run the attack still completes, but `accruedFeesUsd18()`
returns `100e18` both before and after `changeStablecoin(usdc8)`, `errorUsd18` is 0 and the probe
receives 0 CORRUPT-USD instead of `99e18`.

**Provenance.** Finding 61176's Recommended Mitigation is "See recommendation for C-2", the payout
overflow finding (AuditVault 61173), which recommends normalizing the internal accounting to a fixed
number of decimals and making `PaymentSettler` convert to and from the configured stablecoin's
decimals at the boundary. The patch implements that in this PoC's model. Remora replied "Fixed in
commits a0b277f, ced21ba" and Cyfrin marked it verified, but the
`remora-projects/remora-smart-contracts` repository is not public (GitHub cannot resolve it, so
the commit links in References do not open; the first hash is also printed with 41 hex digits), and
only the summary edition of Cyfrin's report is published, so the shipped code could not be checked.
The rescale-on-swap code in the Remediation section (the PoC's `PaymentSettlerFixed` control) also
works for this single field, but it has to rescale every raw-unit field on every swap; the
fixed-unit approach needs no migration.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi.sol](patch/src/test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi.sol);
[test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi_patch.sol](test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_accounting_corrupted_on_stablecoin_change` (control, original code) | PASS: `100e18` before the swap, `1e18` after it; `99e18` minted to the corruption probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the swap to the 8-decimal token happens, the settler stores and reports `100e18`; error 0, 0 minted to the probe |
| `test_patched_feesAcrossStablecoinsStayCorrect` (functionality) | PASS: fees of `100e6` (6 decimals), `50e8` (8 decimals) and `25e18` (18 decimals) accrue across swaps to `175e18`, unchanged after swapping back to the 6-decimal token |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `PaymentSettler`. "Go to the fix" stops in `accrueFee`, where the
`100e6` fee is booked as `100e18`.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61176-accounting-on-paymentsettler-will-be-corrupted-when-changing.md
- Cyfrin report (Remora Pledge, 2025-07-04, Dacian): https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Vulnerable code — `PaymentSettler.sol#L195-L198`: https://github.com/remora-projects/remora-smart-contracts/blob/audit/Dacian/contracts/PaymentSettler.sol#L195-L198
- Fix commit `a0b277f`: https://github.com/remora-projects/remora-smart-contracts/commit/a0b277fe4a59354f3b3783c4b8c06eb60f5157610
- Fix commit `ced21ba`: https://github.com/remora-projects/remora-smart-contracts/commit/ced21ba9758b814eb48a09a5e792aa89cc87e8f5
