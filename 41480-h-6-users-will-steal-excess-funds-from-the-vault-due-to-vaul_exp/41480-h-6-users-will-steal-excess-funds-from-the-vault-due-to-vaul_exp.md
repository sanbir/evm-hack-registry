# Cork — expiry redeem pays RA twice because the withdrawal pool is not debited

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/missing-check`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul_exp.sol](test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.md -->
<!-- date: 2024-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the caller extracts **2,000 RA** from a pool that held **1,000 RA**; the next depositor loses the deposit |
| **Protocol** | Cork, `VaultPoolLib.redeem` / `__tryRedeemExcessFromAmmPool` |
| **Vulnerable code** | excess is added to the payout and `raBalance` / `paBalance` are not decreased |
| **Bug class** | Withdrawal-pool accounting is left stale, then counted again |
| **Finding** | Sherlock #144 — Cork Protocol, August 2024 · id 41480 |
| **Report** | [Sherlock issue 144](https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/144) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`redeemExpired` takes the excess path when the caller asks for more than `userEligible`. The inner helper is a view: it prices the excess with `raExchangeRate` and returns the sum, but it never decreases `withdrawalPool.raBalance` or `paBalance`. The vault still transfers the full amount.

The next issuance's `reserve()` still reads that stale balance. A second redeem pays it again out of the new deposit. The caller ends with 2,000 RA. The vault and the victim are at zero, while `raBalance` still reads 1,000.

The fixed path debits the pool and pays only the 400 RA that was actually requested.

## The vulnerable code

```solidity
(raOut, paOut) = __tryRedeemfromWithdrawalPool(amountAttributed);
withdrawnFromAmm = (excessAmount * withdrawalPool.raExchangeRate) / 1e18; // @> VULN
raOut += withdrawnFromAmm;
```

`__tryRedeemfromWithdrawalPool` is `view`. Nothing writes `raBalance` or `paBalance`.

```diff
-(raOut, paOut) = __tryRedeemfromWithdrawalPool(amountAttributed);
+(raOut, paOut) = __redeemfromWithdrawalPool(amountAttributed); // debits raBalance and paBalance
```

## Attack walkthrough

1. The pool holds 1,000 RA. The caller is eligible for 400 and calls `redeemExpired(1000)`.
2. The excess of 600 is priced at the 1:1 exchange rate and added to the 400. The vault transfers 1,000 RA.
3. `raBalance` and `paBalance` are still 1,000.
4. The victim deposits 1,000 RA. `reserve()` sets `phantomClaim` to the stale `raBalance`.
5. `redeemStale` transfers that 1,000. The caller now holds 2,000 RA.

## Diagrams

```mermaid
flowchart TD
  A["Partial request redeems more than userEligible"] --> B["Excess is priced and paid"]
  B --> C["raBalance and paBalance stay unchanged"]
  C --> D["Next depositor sends 1000 RA"]
  D --> E["reserve still counts the old balance"]
  E --> F["Second redeem takes the new deposit"]
```

## Impact

The caller takes the original 1,000 RA and the victim's 1,000 RA. Other withdrawal-pool claims cannot be paid. The vault is insolvent while its own accounting still shows a 1,000 RA balance.

## Fix

**Debit the withdrawal pool and do not pay unbacked excess.** `__tryRedeemExcessFromAmmPool` is no longer a `view`. It subtracts the attributed redemption from `withdrawalPool.raBalance` and `paBalance`, and it does not add the excess to the payout. `redeemExpired`'s signature and the storage layout are unchanged. `VaultFixed` is left as it was.

```diff
-    /// Quoted shape of VaultPoolLib.__tryRedeemExcessFromAmmPool. The inner
-    /// redeem is the view helper, so the withdrawal-pool balances stay put.
-    function __tryRedeemExcessFromAmmPool(uint256 amountAttributed, uint256 excessAmount)
+    /// Attributed redemption debits the withdrawal pool. No AMM balance
+    /// backs the excess here, so that leg is not added to the payout.
+    function __tryRedeemExcessFromAmmPool(uint256 amountAttributed, uint256)
         internal
-        view
         returns (uint256 raOut, uint256 paOut, uint256 withdrawnFromAmm)
     {
         (raOut, paOut) = __tryRedeemfromWithdrawalPool(amountAttributed);
-        withdrawnFromAmm = (excessAmount * withdrawalPool.raExchangeRate) / 1e18; // @> VULN: excess RA is paid while raBalance and paBalance are not decreased
-        raOut += withdrawnFromAmm;
+        withdrawalPool.raBalance -= raOut;
+        withdrawalPool.paBalance -= paOut;
+        withdrawnFromAmm = 0;
     }
```

**Why it stops the exploit.** `run()` still calls `redeemExpired(1000 ether)`. The return is 400 RA, so `require(first == 1000 ether, "first redeem paid the whole pool")` reverts. The 400 RA transfer is rolled back: the attacker holds 0, the victim still holds 1,000 RA, and the vault still holds 1,000 RA. An honest `redeemExpired(1000 ether)` pays 400 RA, leaves both pool balances at 600 RA, and a following 1,000 RA deposit is still in the vault after `redeemStale` pays only that remaining 600 RA.

**Provenance.** [Sherlock issue 144](https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/144) says to call `__redeemfromWithdrawalPool` instead of the view helper. That sample is still marked `view`, so it cannot debit storage. Cork's later [`VaultPoolLib`](https://github.com/Cork-Technology/Depeg-swap/blob/main/contracts/libraries/VaultPoolLib.sol) deletes the expiry-redeem helpers instead of patching them (`reserve` sets `totalLvWithdrawn` to 0). This model has no replacement redeem path and no `ammLiquidityPool`, so the patch debits the attributed `ra` and `pa` in place and does not pay the excess.

**Verified with Foundry.** The patched copy is [patch/src/test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.sol](patch/src/test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.sol). [test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul_patch.sol](test/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul_patch.sol) runs the same `Exploit` against it.

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stale_withdrawal_pool_pays_the_next_deposit` (control, original code) | PASS: attacker holds 2,000 RA, victim and vault hold 0, `raBalance` stays 1,000 RA |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `first redeem paid the whole pool`; attacker 0, victim 1,000 RA, vault 1,000 RA |
| `test_patched_eligibleRedeemLeavesTheNextDeposit` (honest excess-path redeem) | PASS: payout 400 RA, pool balances 600, and the next 1,000 RA deposit is still in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the `raBalance` debit.

## Sources

- [AuditVault 41480](https://github.com/Auditware/AuditVault/blob/main/findings/41480-h-6-users-will-steal-excess-funds-from-the-vault-due-to-vaul.md)
- [Sherlock judging issue 144](https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/144)
- [Cork contest repo](https://github.com/sherlock-audit/2024-08-cork-protocol) — `VaultPoolLib.__tryRedeemExcessFromAmmPool`
