# Particle — openPosition charges a fee on the user's own marginFrom

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Particle |
| **Finding** | Cantina, February 2024, AuditVault 40715 |
| **Vulnerable code** | `openPosition` fees `marginFrom + amountFromBorrowed` |
| **Harm** | A 6000 marginFrom with nothing borrowed pays 60. The fair fee is 0. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`openPosition` sets the fee base to `marginFrom + amountFromBorrowed`. `marginFrom` is collateral the user posts, not a borrow. At ETH 3000, a long that posts 6000 of the quote asset is charged on that 6000. With `feeFactor` 100 and `BASIS_POINT` 10000 the fee is 60.

The same open with `marginFrom` 0 and `marginTo` 2 charges 0. Users who follow the marginFrom path pay 60 that the borrowed-only formula does not charge.

## The vulnerable code

```solidity
if (cache.feeFactor > 0) {
    // @> VULN: marginFrom is the user's own collateral, but it is added into the fee base.
    cache.feeAmount = ((params.marginFrom + cache.amountFromBorrowed) * cache.feeFactor) / Base.BASIS_POINT;
}
```

Fair base, which is what the report recommends:

```solidity
cache.feeAmount = (cache.amountFromBorrowed * cache.feeFactor) / Base.BASIS_POINT;
```

## Root cause

The fee is described as a charge on borrowed principal, but the product also includes `marginFrom`. Supplying the other side as `marginTo` zeroes `marginFrom` and drops that part of the fee. The two ways of posting the same collateral do not pay the same fee.

## Preconditions

`feeFactor` is 100. The open borrows nothing, so `amountFromBorrowed` is 0. The user holds 6000 of the margin token. One transaction.

## Attack walkthrough

1. The trader is minted 6000 and approves the book.
2. `openPosition` with `marginFrom` 6000 and `marginTo` 0.
3. The fee line computes `(6000 + 0) * 100 / 10000 = 60`.
4. The book pulls 60. Its balance is 60. `fairFee(0)` is 0.
5. A second open with `marginFrom` 0 and `marginTo` 2 returns 0. The book still holds 60.

Control opens with `marginTo` only. The fee is 0.

## Diagrams

```mermaid
flowchart TD
    A["Trader posts 6000 as marginFrom"] --> B["openPosition adds marginFrom into the fee base"]
    B --> C["VULN: fee is 60"]
    C --> D["Fair fee on a zero borrow is 0"]
    D --> E["marginTo path charges 0"]
    E --> F["Protocol keeps the extra 60"]
```

## Impact

The trader pays 60 units that a borrowed-only fee would not take. The marginTo path pays 0 for the same shape of position, so marginFrom users are the ones overcharged.

## Remediation

Drop `marginFrom` from the fee base, or charge `marginTo` as well so the two paths match.

## Fix

**Charge the open fee on the borrowed amount only.** The fee line in `openPosition` drops
`params.marginFrom` from the base and keeps `cache.amountFromBorrowed`. That is the only code
change: the storage layout, the interface and the fee factor are as before.

```diff
         if (cache.feeFactor > 0) {
-            // @> VULN: marginFrom is the user's own collateral, but it is added into the fee base.
-            cache.feeAmount = ((params.marginFrom + cache.amountFromBorrowed) * cache.feeFactor) / Base.BASIS_POINT;
+            // FIX: marginFrom is the user's own collateral, so only the borrowed amount is fee-charged.
+            cache.feeAmount = (cache.amountFromBorrowed * cache.feeFactor) / Base.BASIS_POINT;
         }
```

**Why it stops the exploit.** The harm is the fee taken on the trader's own 6000 marginFrom:
`(6000 + 0) * 100 / 10000 = 60` with nothing borrowed. With the fix the same open computes
`(0 * 100) / 10000 = 0`, so `openPosition` skips the transfer. The run's check that it was charged
60 (`require(charged == 60, ...)`) reverts with `6000 marginFrom is charged 60`, the run is rolled
back and the book holds 0. A trader making the same open directly is charged 0 and keeps all 6000,
and posting the collateral as `marginFrom` or as `marginTo` now pays the same fee.

**Provenance.** Cantina's recommendation (cccz): do not charge fees on `marginFrom`, i.e.
`feeAmount = amountFromBorrowed * feeFactor / BASIS_POINT`; its alternative is to charge
`marginTo` as well. Particle marked the finding "Mitigated" and kept the `feeAmount` calculation
unchanged, citing its design and server-side signature, so there is no protocol fix commit. The
patch applies the first recommendation on the fee line. The Remediation section above lists both
options; the patch takes the first.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge.sol](patch/src/test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge.sol);
[test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge_patch.sol](test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_marginFrom_is_charged` (control, original code) | PASS: fee charged 60, fair fee 0, book holds 60 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `6000 marginFrom is charged 60`; book holds 0; a direct 6000 marginFrom open is charged 0 and the trader keeps 6000 |
| `test_patched_marginFromAndMarginToPaySameFee` (functionality) | PASS: both open paths work and pay the same fee (0 on a zero borrow); `fairFee(6000)` is still 60 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed book. "Go to the fix" stops on the fee branch of `openPosition`; the
borrowed-only product two lines below is a constant 0 here, so the compiler folds it into that branch.

## How to reproduce

```bash
cd 40715-openposition-should-not-charge-fees-on-marginfrom-or-charge_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_particle_feb2024.pdf
- Reduced from the `feeAmount` expression quoted in that finding. Particle's server-side signature is not what this reduction exercises. The fee product itself is.
