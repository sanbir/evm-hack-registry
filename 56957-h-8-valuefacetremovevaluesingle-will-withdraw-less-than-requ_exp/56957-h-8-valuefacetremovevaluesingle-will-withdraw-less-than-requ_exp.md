# Burve: removeValueSingle withdraws less than required (unaccounted tax)

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-04-burve/blob/44cba36e2a0c3cd7b6999459bf7746db92f8cc0a/Burve/src/multi/closure/Closure.sol#L288 -->

## Root cause

removeValueSingle withdraws only removedBalance (tax already deducted) from the vertex vault instead of removedBalance + realTax, so the vault releases 10e18 (realTax) fewer tokens than the op needs and the booked tax earnings are unbacked - a DoS once the compensating double-tax is fixed.

```solidity
        vertex.withdraw(removedBalance); // @> VULN (this line)
```

## Why it's exploitable here

removeValueSingle withdraws only removedBalance (tax already deducted) from the vertex vault instead of removedBalance + realTax, so the vault releases 10e18 (realTax) fewer tokens than the op needs and the booked tax earnings are unbacked - a DoS once the compensating double-tax is fixed.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Vulnerable line"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["removeValueSingle withdraws only removedBalance (tax already"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L73** — Step: Executes `uint256 realTax = nominalTax;`
2. **L75** — Vulnerable line: Executes `vertex.withdraw(removedBalance);`
3. **L79** — Step: Executes `token.transfer(recipient, removedBalance);`
4. **L80** — Step: Executes `userReceived = removedBalance;`
5. **L81** — Step: Executes `earningsBooked = realTax;`
6. **L90** — Step: Executes `contract Exploit {`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Return the full remove from the closure so the vault withdraw covers the tax.** `Closure.removeValueSingle` now returns `grossAmount` instead of `grossAmount - nominalTax`, matching the accounting Burve shipped. The facet still withdraws `removedBalance`, which is now the full 1000e18, and pays the caller `removedBalance - realTax`; the other changed lines are comments updated to match. Storage layout and the external interface are unchanged. This is the fix Burve shipped ([commit ca58c88](https://github.com/itos-finance/Burve/commit/ca58c88be97e8f3f7a4617b171377d77fca52cdc)).

```diff
-    /// @notice Returns (removedBalance = gross - tax, nominalTax = tax).
+    /// @notice Returns (removedBalance = gross, nominalTax = tax).
     function removeValueSingle(uint256 grossAmount) external pure returns (uint256 removedBalance, uint256 nominalTax) {
         nominalTax = (grossAmount * FEE_BPS) / 10_000;
-        removedBalance = grossAmount - nominalTax; // tax DEDUCTED before returning
+        removedBalance = grossAmount; // FIX: tax is not deducted; the facet withdraws the full remove
     }
 ...
-        vertex.withdraw(removedBalance); // @> VULN: withdraws only removedBalance; the mitigation requires withdrawing removedBalance + realTax, so the vault releases `realTax` fewer tokens than the op needs
+        vertex.withdraw(removedBalance); // FIX effect: Closure now returns the gross amount, so this withdraw covers payout + tax
 
         // the facet now owes: the user their payout AND `realTax` booked as earnings,
-        // but it only pulled `removedBalance` out of the vault
-        token.transfer(recipient, removedBalance); // user is paid the taxed amount
-        userReceived = removedBalance;
-        earningsBooked = realTax; // booked as protocol earnings — but no tokens were withdrawn to back it
+        // and it pulled both out of the vault above
+        token.transfer(recipient, removedBalance - realTax); // FIX: pay net of tax, matching realRemoved - realTax
+        userReceived = removedBalance - realTax;
+        earningsBooked = realTax; // booked as protocol earnings, backed by the realTax kept from the withdraw
```

**Why it stops the exploit.** The run still mints 1000e18 into the vertex vault and calls `removeValueSingle` for 1000e18. The closure returns 1000e18, the vault releases 1000e18, and the caller is paid 990e18. The exploit then requires `vaultReleased == 990e18`, so `run()` reverts with `vault released != removedBalance`. The 10e18 unbacked-tax mint to the harm probe never happens. An honest call of the same function releases 1000e18, pays 990e18, and leaves 10e18 in the facet backing `earningsBooked`.

**Provenance.** Sherlock issue 406 recommended calculating `realTax` before the vault withdraw and adding it to `realRemoved`. Burve instead stopped deducting tax inside `Closure.removeValueSingle` (`removedAmount += untaxedRemove`) in [commit ca58c88](https://github.com/itos-finance/Burve/commit/ca58c88be97e8f3f7a4617b171377d77fca52cdc), so the facet's existing withdraw of the returned amount already pulls the tax. The same commit also computes `realTax` from `realRemoved` (finding 56955). This PoC already models a non-zero `realTax`, so the patch applies the Closure change and pays the caller `removedBalance - realTax`, matching the facet's post-fix `removedBalance = realRemoved - realTax`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ.sol](patch/src/test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ.sol); [test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ_patch.sol](test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_removeValueSingle_withdrawsLessByTax` (control, original code) | PASS: vault released 990e18, shortfall 10e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `vault released != removedBalance`; mint rolled back, harm probe empty |
| `test_patched_removeStillPaysNetOfTax` (functionality) | PASS: vault releases 1000e18, caller paid 990e18, facet keeps 10e18 backing the booked tax |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed contracts. "Go to the fix" stops on `vertex.withdraw(removedBalance)`: its code is unchanged, but because `Closure.removeValueSingle` (line 54) now returns the gross amount, it pulls 1000e18.
