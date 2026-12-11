# Astrolab — deposit and redeem take 10 percent off the gross amount

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit_exp.sol](test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — deposit of 110 mints **99** shares instead of **100**, and redeem of 110 pays **99** instead of **100** |
| **Protocol** | Astrolab `As4626` |
| **Vulnerable code** | `previewDeposit` and `previewRedeem` use `subBp` on the gross amount |
| **Bug class** | The fee is taken off an amount that already includes the fee |
| **Finding** | Pashov Audit Group — Astrolab · id 58102 |
| **Report** | [Astrolab security review](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Price is 1:1 and the entry and exit fee is 10 percent, the numbers in the report.

`previewMint(100)` uses `addBp` and costs **110**. That is a 10 asset fee, which is the intended charge. `previewDeposit(110)` uses `subBp` and mints **99** shares. The amount 110 already includes the fee, so the fair share count is `110 * 10000 / 11000 = 100`. The depositor is short **1 share**.

`previewRedeem(110)` uses the same `subBp` and pays **99** assets. The fair payout is **100**. The shareholder is short **1 asset**. `previewWithdraw(100)` uses `addBp` and burns 110 shares to pay 100, which is the consistent fee.

## The vulnerable code

```solidity
function previewDeposit(uint256 amount) public pure returns (uint256) {
    uint256 shares = convertToShares(amount);
    return shares * (BP - FEE) / BP;
}

function previewRedeem(uint256 shares) public pure returns (uint256) {
    uint256 assets = convertToAssets(shares);
    // @> VULN: subBp of the gross amount, not amount * base / (base + fee)
    return assets * (BP - FEE) / BP;
}
```

`subBp` is `amount * 9000 / 10000`. The report's fix is `amount * base / (base + fee)`.

## Root cause

`mint` and `withdraw` treat the user number as the net amount and add the fee on top. `deposit` and `redeem` treat the user number as the gross amount and then take 10 percent off it. The second pair charges the fee on a base that already contains the fee.

## Preconditions

- Share price is 1:1, as in the report's example.
- The fee is 1,000 bps, 10 percent.
- The worked amounts are 100 and 110, scaled by 1 ether.

## Attack walkthrough

1. `previewMint(100 ether)` returns 110 ether.
2. The fair deposit of 110 ether is 100 ether of shares.
3. A depositor pays 110 ether and is minted 99 ether of shares.
4. A shareholder redeems 110 ether of shares and is paid 99 ether of assets.
5. Each path is short 1 ether against `amount * 10000 / 11000`.

Control: both previews use `amount * 10000 / 11000`. The deposit mints 100 shares and the redeem pays 100 assets.

## Diagrams

```mermaid
flowchart TD
  A["mint 100 costs 110"] --> B["deposit 110 mints 99"]
  B --> C["Fair deposit is 100 shares"]
  C --> D["redeem 110 pays 99"]
  D --> E["Fair redeem pays 100"]
```

## Impact

Every `deposit` and every `redeem` overcharges by the difference between `subBp` and `base / (base + fee)`. On the report's 110-unit example that is **1 unit** of shares on the way in and **1 unit** of assets on the way out. The extra stays in the vault and benefits the remaining shareholders.

## Remediation

`previewDeposit` should return `convertToShares(amount) * 10000 / 11000`. `previewRedeem` should return `convertToAssets(shares) * 10000 / 11000`. Leave `addBp` on `previewMint` and `previewWithdraw`.

## Fix

**Take the deposit and redeem fee as `amount * BP / (BP + FEE)`.** `previewDeposit` and
`previewRedeem` divide the gross amount by `BP + FEE` instead of taking `FEE` bps off it, so
they become the exact inverses of `previewMint` and `previewWithdraw`. Nothing else changes:
same state variables, same functions and signatures. This is the fix Astrolab shipped in the
review's fixes commit ([As4626.sol at f34c311](https://github.com/AstrolabDAO/strats/blob/f34c311f3c5fe6adac4522a9f2a9ead75b8d639a/src/abstract/As4626.sol#L469-L514)),
where both previews call `AsMaths.revSubBp` = `mulDiv(amount, BP_BASIS, BP_BASIS + basisPoints)`.

```diff
     function previewDeposit(uint256 amount) public pure returns (uint256) {
         uint256 shares = convertToShares(amount);
-        return shares * (BP - FEE) / BP;
+        return shares * BP / (BP + FEE); // FIX: revSubBp, the fee is inside the gross amount
     }
 
     function previewRedeem(uint256 shares) public pure returns (uint256) {
         uint256 assets = convertToAssets(shares);
-        // @> VULN: subBp of the gross amount, not amount * base / (base + fee)
-        return assets * (BP - FEE) / BP;
+        // FIX: revSubBp, amount * base / (base + fee), as previewWithdraw's addBp implies
+        return assets * BP / (BP + FEE);
     }
```

**Why it stops the exploit.** The overcharge comes from taking 10 percent off an amount that
already contains the fee. With the fix, `deposit(110)` mints `110 * 10000 / 11000 = 100` shares
and `redeem(110)` pays 100 assets, so the fee is 10 on every path, the same as `mint(100)` and
`withdraw(100)` charge. The PoC's run checks that the deposit minted the short 99; it got 100, so
`run()` reverts with `deposit mints 99` and nothing is redeemed short (the vulnerable run paid
the shareholder 99 instead of 100).

**Provenance.** Pashov's recommendation (`convertToShares(amount) * base / (base + fee)` and
the same for `previewRedeem`) is what Astrolab shipped in fixes commit `f34c311`. That commit
also adds receiver/owner-based fee exemption and rounding direction to `convertTo*`; those
address other findings and are left out. The PoC's vault has a fixed 1:1 price and fee, so the
formula is written inline.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.sol](patch/src/test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.sol);
[test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit_patch.sol](test/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_deposit_and_redeem_overcharge_by_one` (control, original code) | PASS: deposit of 110 mints 99 shares, redeem of 110 pays 99 assets; fair is 100 each |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deposit mints 99`; replaying the same deposit and redeem gives 100 shares and 100 assets |
| `test_patched_depositRedeemMatchMintWithdraw` (functionality) | PASS: `previewDeposit(previewMint(100)) = 100`, `previewRedeem(previewWithdraw(100)) = 100`; deposit 110 mints 100, redeem 55 pays 50, the vault keeps exactly the fees |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the corrected fee formula as the
deposit computes its shares (via IR, `previewDeposit` and `previewRedeem` now share this line).

## Sources

- [AuditVault finding 58102](https://github.com/Auditware/AuditVault/blob/main/findings/58102-h-05-fee-calculation-mismatch-in-mint-deposit-redeem-and-wit.md)
- [Pashov, Astrolab security review](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md)

### Taxonomy

- `vuln/logic/fee-calculation` · `vuln/defi/fee-manipulation`
