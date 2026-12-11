# Sweep n' Flip — WERC721.royaltyInfo pays 0.1% when the bridge stored 1%

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/precision-loss
>
> The finding file has no `vuln/` tag. Genome on the finding is fee-calculation, fee-theft, and royalty-edge-cases.

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a 1 ETH sale pays 0.001 ETH of royalty instead of the fair 0.01 ETH. The creator is short 0.009 ETH. The seller keeps it. |
| **Protocol** | [Sweep n' Flip](https://www.sweepnflip.io/) bridge / WERC721 |
| **Vulnerable code** | `WERC721.royaltyInfo` — `salePrice * percentage / 1 ether` |
| **Bug class** | Percentage unit mismatch between Bridge and the wrapper |
| **Finding** | Cantina — Sweep n' Flip bridge, November 2024 · #46496 · slowfi |
| **Report** | [cantina_sweepnflip_bridge_november2024.pdf](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.md) |
| **Compiler** | solc 0.8.27, cancun, via_ir |

---

## TL;DR

1. Bridge's default 1% is `0.001 ether`.
2. `WERC721.royaltyInfo` does `salePrice * percentage / 1 ether`, which only yields 1% when `percentage` is `0.01 ether`.
3. A collection with no royalty is stored at the bridge's 1% unit, `0.001 ether`.
4. A 1 ETH sale pays the receiver **0.001 ETH**. The fair 1% is **0.01 ETH**.
5. The control stores 1% as `100` and divides by `10_000`. The same sale pays 0.01 ETH.

The report's `console.log` is a debug print and is not part of the arithmetic. It is omitted here.

---

## The vulnerable code

```solidity
function _getRoyaltyPercentage(address nftContract) public view returns (uint256) {
    try IERC2981(nftContract).royaltyInfo(0, 10000) returns (address, uint256 royaltyAmount) {
        return royaltyAmount > 0 ? royaltyAmount : 0.001 ether; // 1% if undefined
    } catch {
        return 0.001 ether; // 1% default
    }
}

function royaltyInfo(uint256 tokenId_, uint256 salePrice_) public view returns (address receiver, uint256 royaltyAmount) {
    uint256 percentage = s_royaltyInfo.originalPercentage + s_royaltyInfo.wrapperPercentage;
    // @> VULN: / 1 ether treats the bridge's 1% (0.001 ether) as 0.1%
    royaltyAmount = salePrice_ * percentage / 1 ether;
    // FIX: store 1% as 100 and return salePrice_ * percentage / 10_000
    receiver = s_royaltyInfo.receiver;
}
```

On the report's own example, `salePrice = 1 ether` and `percentage = 0.001 ether`:

- paid: `1 ether * 0.001 ether / 1 ether = 0.001 ether` (0.1%)
- fair: `1 ether * 1 / 100 = 0.01 ether` (1%)

## Root cause

Two contracts disagree on what the percentage word means. Bridge writes `0.001 ether` and calls it 1%. The wrapper divides by `1 ether`, so that same word is 0.1% of the sale. The later fix changed the 1% constant to `100` and made the division match that unit.

## Preconditions

- A wrapped collection whose royalty percentage was taken from the bridge default (undefined ERC-2981, so `0.001 ether`).
- A sale whose price is passed into `royaltyInfo`. The PoC uses 1 ETH, the number in the report.

## Attack walkthrough

1. `_getRoyaltyPercentage` on a collection that returns 0 reads the `0.001 ether` default.
2. That value is stored as `originalPercentage`. `wrapperPercentage` is 0.
3. `buy` calls `royaltyInfo(1, 1 ether)`.
4. The division returns 0.001 ETH. The sale transfers 0.001 ETH to the receiver and 0.999 ETH to the seller.
5. The fair 1% computed beside the sale is 0.01 ETH. The two numbers are not equal.

## Diagrams

```mermaid
flowchart TD
    A["Bridge default 1 percent is 0.001 ether"] --> B["WERC721 stores that word as originalPercentage"]
    B --> C["Sale of 1 ETH calls royaltyInfo"]
    C --> D["royaltyAmount = 1 ETH times 0.001 ether divided by 1 ether"]
    D --> E["Receiver is paid 0.001 ETH"]
    E --> F["Fair 1 percent of 1 ETH is 0.01 ETH"]
    F --> G["Creator is short 0.009 ETH and the seller keeps it"]
```

## Impact

The royalty receiver is underpaid by 10x on every sale that uses the bridge's 1% unit. On this 1 ETH sale the receiver gets 0.001 ETH and the seller keeps 0.999 ETH. The missing 0.009 ETH is the creator's royalty. The control, with 1% stored as 100 and a divisor of 10_000, pays the receiver 0.01 ETH and the seller 0.99 ETH.

## PoC

```bash
cd 46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio_exp
forge test -vv
```

`test_exploit_sale_pays_wrong_royalty` asserts paid is 0.001 ETH, fair is 0.01 ETH, the receiver balance is 0.001 ETH, and the seller balance is 0.999 ETH. `test_control_fixed_royalty_pays_one_percent` asserts the fixed `royaltyInfo` pays 0.01 ETH.

## Remediation

Use one unit in both contracts. The fix described in the report stores 1% as 100 and divides by 10_000:

```diff
- uint256 percentage = s_royaltyInfo.originalPercentage + s_royaltyInfo.wrapperPercentage;
- royaltyAmount = salePrice_ * percentage / 1 ether;
+ uint256 percentage = 100; // 1%, same constant the bridge now writes
+ royaltyAmount = salePrice_ * percentage / 10_000;
```

The stored percentage and the divisor have to move together. Changing only the constant, or only the divisor, pays a different wrong amount.

## Fix

**Use basis points for royalty percentages in both the bridge and the wrapper.** The bridge's 1%
default becomes `100` instead of `0.001 ether` (in the undefined-royalty branch and in the `catch`
branch), and `WERC721.royaltyInfo` divides by `10_000` instead of `1 ether`. Nothing else changes:
the storage layout, the `RoyaltyData` struct and both interfaces are as before. This is the fix
Sweep n' Flip shipped in `snf-bridge-contracts-v1` PR 11, as Cantina's fix review describes it
([report](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf), finding 3.2.2).

```diff
 contract Bridge {
     function _getRoyaltyPercentage(address nftContract) public view returns (uint256) {
         try IERC2981(nftContract).royaltyInfo(0, 10000) returns (address, uint256 royaltyAmount) {
-            return royaltyAmount > 0 ? royaltyAmount : 0.001 ether; // 1% if undefined
+            return royaltyAmount > 0 ? royaltyAmount : 100; // 1% if undefined (FIX: basis points, 100 = 1%)
         } catch {
-            return 0.001 ether; // 1% default
+            return 100; // 1% default (FIX: basis points)
         }
     }
 }
 
 contract WERC721 is IRoyalty {
     // ...
     function royaltyInfo(uint256 tokenId_, uint256 salePrice_) public view returns (address receiver, uint256 royaltyAmount) {
         tokenId_;
         uint256 percentage = s_royaltyInfo.originalPercentage + s_royaltyInfo.wrapperPercentage;
-        // @> VULN: / 1 ether treats the bridge's 1% (0.001 ether) as 0.1%
-        royaltyAmount = salePrice_ * percentage / 1 ether;
+        // FIX: percentages are basis points, the unit the bridge writes (100 = 1%)
+        royaltyAmount = salePrice_ * percentage / 10_000;
         // FIX: store 1% as 100 and return salePrice_ * percentage / 10_000
         receiver = s_royaltyInfo.receiver;
     }
```

**Why it stops the exploit.** The harm comes from one percentage word read in two units: the bridge
writes `0.001 ether` as 1% and the wrapper divides it by `1 ether`, so a 1 ETH sale pays 0.001 ETH.
With the fix the bridge's 1% is `100`, and `100 / 10_000` is 1%. The PoC's run checks that the
bridge returned the mismatched `0.001 ether` unit (`require(onePercent == 0.001 ether)`). It now gets
`100`, so it reverts with `bridge 1% unit` and the whole run is rolled back: no sale at 0.1%, the
receiver and seller hold 0, and the 1 ETH returns to the caller. The same steps carried out on the
patched contracts (bridge default, `setRoyalty`, a 1 ETH `buy`) pay the receiver 0.01 ETH and the
seller 0.99 ETH.

**Provenance.** Cantina's recommendation was to align the percentage representations of the two
contracts. Sweep n' Flip fixed it in `snf-bridge-contracts-v1` PR 11, and Cantina verified that
"the constant for 1% is now updated to be 100" and that `royaltyInfo` calculates as expected. That
repository is not public, so the patch applies the fix as the report describes it; the `10_000`
divisor is the one that makes `100` equal 1%. Basis points are also the unit the bridge's other
branch already produces: `royaltyInfo(0, 10000)` of a collection with a 5% royalty returns 500. The
Remediation section above shows `uint256 percentage = 100;` inside `royaltyInfo`. That is the
shape of the PoC's control contract, not the shipped fix: hardcoding the percentage would ignore the
collection's own royalty and the wrapper fee. The shipped fix keeps the stored percentages and
changes the bridge's constant and the divisor.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.sol](patch/src/test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.sol);
[test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio_patch.sol](test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sale_pays_wrong_royalty` (control, original code) | PASS: paid 0.001 ETH, fair 0.01 ETH; receiver 0.001 ETH, seller 0.999 ETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bridge 1% unit`; receiver and seller hold 0. The same steps by hand: bridge 1% is 100, a 1 ETH sale pays the receiver 0.01 ETH and the seller 0.99 ETH |
| `test_patched_royaltyPercentagesAreBasisPoints` (functionality) | PASS: a 5% collection reads as 500, the `catch` default is 100; 5% + 1% wrapper fee on 2 ETH is 0.12 ETH; the wrapper pays the collection's own 5% (0.15 ETH on 3 ETH); a 2 ETH sale pays the creator 0.1 ETH and the seller 1.9 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contracts. "Go to the fix" stops on the bridge's 1% default, now `100`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.md
- Cantina report (November 2024): https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf
- The quoted `royaltyInfo` and `_getRoyaltyPercentage` are the report's own snippets. The bridge repository was not public at the audited commit; the arithmetic above is those snippets.
