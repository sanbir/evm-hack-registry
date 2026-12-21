# Burve — Incorrect handling of ERC4626 vaults with fees

> **Vulnerability classes:** fee-accounting · direct-drain

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — depositors extract full value while fee hole hits residual LPs |
| **Protocol** | Burve multi-token pool (ValueFacet → ERC4626 vertex) |
| **Vulnerable code** | `ValueFacet.addValue` deposits exact `realNeeded` into fee-taking ERC4626 |
| **Bug class** | Fee-on-deposit not covered / not accounted |
| **Finding** | Sherlock 2025-04-burve · #56950 · H-1 · newspacexyz et al. |
| **Report** | [sherlock-audit/2025-04-burve-judging](https://github.com/sherlock-audit/2025-04-burve-judging) |
| **Fix** | [itos-finance/Burve#71](https://github.com/itos-finance/Burve/pull/71) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Pool deposits user tokens into an ERC4626 that takes a 1% deposit fee.
2. Protocol still credits full `value` despite fewer shares minted.
3. User withdraws full credited value; 1% hole is socialized onto residual LPs.
4. **HARM:** residual insolvency (seed short 1e18 after Alice's round-trip).

---

## The vulnerable code

```solidity
function addValue(address recipient, uint256 value) external {
    token.transferFrom(msg.sender, address(this), realNeeded);
    vault.deposit(realNeeded, address(this)); // @> VULN: no fee coverage; full value credited
    valueOf[recipient] += value;
    totalValue += value;
}
```

**Fix:** transfer extra tokens to cover fees, or credit only net shares.

---

## Root cause

Nominal value is booked 1:1 with pre-fee assets; vault fee is ignored.

## Attack walkthrough

1. Seed pool: 1000 assets = 1000 value.
2. Alice deposits 100; vault mints 99 shares; Alice credited 100 value.
3. Alice withdraws 100 → redeems 100 shares from residual.
4. **HARM:** seed left with 999 assets against 1000 credited value.

## Diagrams

```mermaid
flowchart TD
    A["Alice deposits 100 assets"] --> B["Fee vault takes 1%"]
    B --> C["99 shares minted"]
    C --> D["Protocol credits 100 value"]
    D --> E["Alice withdraws 100"]
    E --> F["Residual LP short 1 asset"]
```

## Impact

Users avoid underlying vault fees; last withdrawers eat the shortfall.

## Sources

- [AuditVault finding #56950](https://github.com/Auditware/AuditVault/blob/main/findings/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock.md)
- [Sherlock issue #70](https://github.com/sherlock-audit/2025-04-burve-judging/issues/70)
- Source: `sherlock-audit/2025-04-burve@44cba36` ValueFacet.sol

## Fix

**Credit only the shares the fee vault actually minted.** `addValue` still pulls `value` tokens and deposits them, then books `minted` shares instead of the pre-fee `value`. Storage layout and the external interface are unchanged.

```diff
     function addValue(address recipient, uint256 value) external {
         uint256 realNeeded = value;
         token.transferFrom(msg.sender, address(this), realNeeded);
         token.approve(address(vault), realNeeded);
-        // Deposit exact amount; fee vault mints fewer shares. // @> VULN
-        vault.deposit(realNeeded, address(this)); // @> VULN: no fee coverage; full value credited
-        // FIX: pull extra tokens to cover fee, OR credit only net shares
-        valueOf[recipient] += value;
-        totalValue += value;
+        uint256 sharesBefore = vault.balanceOf(address(this));
+        vault.deposit(realNeeded, address(this));
+        // Credit only the shares the vault minted, so a deposit fee is not socialized.
+        uint256 minted = vault.balanceOf(address(this)) - sharesBefore;
+        valueOf[recipient] += minted;
+        totalValue += minted;
     }
```

**Why it stops the exploit.** Alice still deposits 100e18 and the 1% vault still mints 99e18 shares. The patched `addValue` credits 99e18, so `totalValue` is 1099e18 against 1099e18 assets. The run then hits `require(valueOf[Alice] == 100e18)` and reverts with `alice credit`. Alice never withdraws 100e18, residual inventory stays 1000e18, and the 1e18 hole is never opened. On a fresh patched pool the same deposit-and-withdraw leaves the seed holder able to redeem the full 1000e18.

**Provenance.** The finding's mitigation ([Sherlock #70](https://github.com/sherlock-audit/2025-04-burve-judging/issues/70)) is to transfer more tokens from users to cover vault fees. Burve instead shipped a `highWaterMark` lock ([PR 71](https://github.com/itos-finance/Burve/pull/71), commit `b9917e9`) that blocks later deposits after a loss; `removeValue` still succeeds, so this reduction's first deposit-then-withdraw would still socialize the fee. Pulling extra tokens would also fail here: `Depositor` only approves `value`. The patch credits the shares the vault actually minted, the other accounting fix named above.

**Verified with Foundry.** The patched copy is [patch/src/test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock.sol](patch/src/test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock.sol). [test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock_patch.sol](test/56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock_patch.sol) runs the same `Exploit.run` against it.

```bash
cd 56950-h-1-incorrect-handling-of-erc4626-vaults-with-fees-sherlock_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Alice credited 100e18 after 99e18 shares minted; residual left with 999e18 assets against 1000e18 credited value |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `alice credit`; replay credits Alice 99e18, she withdraws 99e18, seed redeems 1000e18 |
| `test_patched_depositCreditsNetAndWithdraws` (functionality) | PASS: seed 1000e18, deposit 100e18 credits 99e18, withdraw 99e18, remaining 1000e18 assets and value; partial seed withdraw of 400e18 leaves 600e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on `valueOf[recipient] += minted`, where Alice is booked 99e18 rather than 100e18.
