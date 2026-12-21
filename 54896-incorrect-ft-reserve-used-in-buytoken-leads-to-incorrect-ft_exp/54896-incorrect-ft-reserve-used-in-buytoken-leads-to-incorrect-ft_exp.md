# Term Structure: a buy ignores the FT just minted and opens 100 extra of GT debt

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 160 FT of GT debt is opened. Only 60 was required, so 100 of the debt is unnecessary |
| **Vulnerable contract** | `Router._buyToken` |
| **Attacker EOA** | `0x0000000000000000000000000000000000548961` (the swap caller) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The transient FT reserve is read after `market.mint` but still holds the pre-mint balance |

## TL;DR

`_buyToken` snapshots `ft.balanceOf` into transient storage, then `market.mint` adds `debtTokenAmtIn` of FT. The shortfall check still reads the snapshot. With a snapshot of 0, a 100 debt-token mint, a 50 token out, and a 10 fee, the router targets 160 and issues 160 of GT debt. The real balance after the mint is 100, so the fair issue is 60. The caller receives the 150 FT payout and owes 100 more GT debt than the post-mint balance required.

## Background

Cantina's February 2025 Term Structure review. `_buyToken` and `_buyExactToken` both compare `getTransientFtReserve()` with `netOut + feeAmt` after `market.mint`. The mint is what increases the real FT balance. The transient word is updated only inside `_issueFtToSelf`, and it is set to the target rather than `balanceOf`.

## The vulnerable code

```solidity
market.mint(address(this), debtTokenAmtIn);
if (address(ft) == address(ft)) {
    uint256 ftReserve = getTransientFtReserve();
    // @> VULN: ftReserve ignores the FT minted on the line above, so extra GT debt is issued
    if (ftReserve < netOut + feeAmt) _issueFtToSelf(ftReserve, netOut + feeAmt);
}
```

`_issueFtToSelf` uses a fee ratio of 0, so the issued amount is `target - staleReserve`.

## Root cause

The transient reserve is the balance from the start of the swap. `market.mint` increases the balance by `debtTokenAmtIn` and does not write the transient word. The later comparison therefore treats freshly minted FT as missing and borrows it again through `issueFt`.

## Preconditions

- The router starts the swap with 0 FT, so the snapshot is 0.
- The caller pays 100 debt tokens. `tokenAmtOut` is 50 and `feeAmt` is 10, so `netOut` is 150 and the target is 160.
- The issue fee ratio is 0.

## Attack walkthrough

1. `setTransientFtReserve` stores 0.
2. `market.mint` pulls 100 debt tokens and mints 100 FT to the router.
3. The check reads the transient 0, sees `0 < 160`, and calls `_issueFtToSelf`.
4. 160 GT debt tokens are minted to the caller. The transient word is then stored as 160, not the real balance.
5. The caller receives 150 FT.
6. The control compares the post-mint balance of 100 with 160 and issues 60. The caller still receives 150 FT.

## Diagrams

```mermaid
flowchart TD
    A["Transient FT reserve is snapshotted at 0"] --> B["market.mint adds 100 FT"]
    B --> C["VULN: the check still reads 0"]
    C --> D["Router issues 160 of GT debt"]
    D --> E["Caller receives 150 FT"]
    E --> F["100 of the GT debt was not required"]
```

## Fix

**Count the FT just minted before measuring the shortfall.** `_buyToken` adds `debtTokenAmtIn` to the transient FT snapshot before comparing it with `netOut + feeAmt`. Storage layout and the external interface are unchanged. `_issueFtToSelf` still writes the target into the transient word. This is the arithmetic Term Structure shipped in [`TermMaxOrder._buyToken`](https://github.com/term-structure/termmax-contract/blob/da560796e9116c3d890b7263a7a19785acf725ea/contracts/v1/TermMaxOrder.sol#L438-L440).

```diff
         if (address(ft) == address(ft)) {
-            uint256 ftReserve = getTransientFtReserve();
-            // @> VULN: ftReserve ignores the FT minted on the line above, so extra GT debt is issued
+            uint256 ftReserve = getTransientFtReserve() + debtTokenAmtIn;
+            // FIX: market.mint added debtTokenAmtIn of FT; measure the shortfall against that balance
             if (ftReserve < netOut + feeAmt) _issueFtToSelf(ftReserve, netOut + feeAmt);
         }
```

**Why it stops the exploit.** The snapshot is 0 and `market.mint` has just added 100 FT. The check now sees 100 against a target of 160, so it issues 60 of GT debt and pays out 150 FT. `Exploit.run` still requires `issued == 160`, so that call reverts with `issued`. The revert rolls the buy back: the caller keeps its 100 debt tokens and holds 0 GT and 0 FT.

**Provenance.** Cantina finding 3.1.3 ([report](https://cdn.cantina.xyz/reports/cantina_competition_term_structure_february2025.pdf)) suggested moving the reserve check above `market.mint` while still passing the pre-mint transient word. That sample still over-issues by `debtTokenAmtIn`. Term Structure marked the finding addressed in PR 4 and PR 5, and the March 2025 fix review verified it. The published `TermMaxOrder._buyToken` passes `getInitialFtReserve() + debtTokenAmtIn` into `_issueFtToSelf`, which returns when that sum already covers the target. This model keeps the comparison at the call site and adds `debtTokenAmtIn` to `getTransientFtReserve()`, which is the same shortfall. The same bug in `_buyExactToken` is not in this model.

**Verified with Foundry.** The patched copy is [patch/src/test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft.sol](patch/src/test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft.sol). [test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft_patch.sol](test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft_patch.sol) runs the same `Exploit` against it. The original tests are the control.

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_issues_100_ft_of_extra_debt` (control, original code) | PASS: 160 GT debt, 150 FT paid, `issued` 160 |
| `test_control_real_balance_issues_only_60` (control, original `_buyTokenFixed`) | PASS: 60 GT debt, 150 FT paid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `issued`; GT debt 0, FT 0, the caller keeps 100 debt tokens |
| `test_patched_buyIssuesThePostMintShortfall` (honest buy) | PASS: the same inputs issue 60 and pay 150 FT; with 60 FT already on the router, the buy pays 150 FT and opens no GT debt |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the line that adds `debtTokenAmtIn` to the transient snapshot.
