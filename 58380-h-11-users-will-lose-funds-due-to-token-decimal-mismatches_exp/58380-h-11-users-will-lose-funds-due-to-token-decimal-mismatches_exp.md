# LEND H-11: cross-chain borrow ignores per-chain token decimals (~1e12× overborrow)

> **Vulnerability classes:** cross-chain · token-decimal-normalization · decimal-mismatch · overborrow
>
> **Reproduction:** a faithful minimal reproduction of `CoreRouter.borrowForCrossChain`
> (Sherlock `2025-05-lend-audit-contest`, commit `713372a1`). The vulnerable
> function is reproduced **verbatim** (marked `@>`); the destination lToken market
> and underlying token are faithful minimal doubles. Local deploy, no fork (this is
> an audit finding — there is no historical exploit tx).

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches-a.md -->
<!-- date: 2025-05 -->

## Root cause

LEND is a cross-chain money market. A borrow is validated on the **source** chain
against the user's collateral, then the amount is relayed over LayerZero to the
**destination** chain, where `CoreRouter.borrowForCrossChain` pays it out:

```solidity
function borrowForCrossChain(address _borrower, uint256 _amount, address _destlToken, address _destUnderlying)
    external
{
    require(crossChainRouter != address(0), "CrossChainRouter not set");
    require(msg.sender == crossChainRouter, "Access Denied");
    require(LErc20Interface(_destlToken).borrow(_amount) == 0, "Borrow failed"); // @> raw source amount
    IERC20(_destUnderlying).transfer(_borrower, _amount);                        // @> unadjusted for dest decimals
}
```

`_amount` is expressed in the **source** token's decimals, but it is used to borrow
and transfer the **destination** token with **no re-scaling**. The same logical
asset can have different decimals per chain (USDC is 6 decimals on Ethereum, but a
bridged/native variant can be 18 on another chain). When the source has *more*
decimals than the destination, the destination transfer over-pays by
`10^(srcDecimals − destDecimals)`.

## Attack walkthrough

```mermaid
flowchart TD
  A["Source chain: borrow validated for 1,000 tokens<br/>src token = 18 decimals → amount = 1_000e18"] --> B["LayerZero relays amount verbatim"]
  B --> C["Dest chain: borrowForCrossChain(_amount = 1_000e18)"]
  C --> D["dest token = 6 decimals; NO rescale"]
  D --> E["borrow(1_000e18) from the dest market"]
  E --> F["transfer(borrower, 1_000e18) raw units of a 6-dec token"]
  F --> G["borrower receives 1e15 tokens instead of 1,000<br/>→ 1e12x overborrow, market drained"]
```

## Impact

- **~1e12× overborrow** when the source token has 18 decimals and the destination
  has 6: a borrow validated as `1_000e18` delivers `1_000e18` raw units of a 6-dec
  token = **1,000,000,000,000,000** tokens where **1,000** were owed. The borrower
  drains the entire destination market against tiny source collateral.
- The mirror case (source 6-dec, destination 18-dec) delivers `1_000e6` raw units of
  an 18-dec token ≈ **0.000000001** token — a tiny underborrow that strands the
  user's collateral for nothing.
- No special setup; triggers on any cross-chain borrow where the asset's decimals
  differ between the two chains.

## PoC

Registry (Foundry, local deploy — exploit path + a decimal-normalizing control):

```bash
cd 58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches_exp
forge test -vv
```

Expected: `test_attacker_overborrowsViaDecimalMismatch` PASS (delivered `1_000e18`
raw units, overborrow factor **1e12**) and `test_control_fixedNormalizesDecimals`
PASS (fixed router delivers exactly `1_000e6` = 1,000 USDC). The browser EVM
Playground (opcode-level replay + marked source lines) is served at
`/hacks/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches/`.

## Remediation

Normalize the amount from the source token's decimals to the destination token's
decimals before borrowing/transferring on the destination chain:

```solidity
uint256 scaled = _amount;
if (srcDecimals > destDecimals) scaled = _amount / (10 ** (srcDecimals - destDecimals));
else if (destDecimals > srcDecimals) scaled = _amount * (10 ** (destDecimals - srcDecimals));
require(LErc20Interface(_destlToken).borrow(scaled) == 0, "Borrow failed");
IERC20(_destUnderlying).transfer(_borrower, scaled);
```

## Fix

**Rescale the cross-chain borrow amount to the destination token's decimals.** The relayed
`_amount` is treated as a common 18-decimal unit, and `borrowForCrossChain()` converts it to the
destination token's own `decimals()` before it borrows and transfers. The function signature,
the access checks and the storage layout are unchanged.

```diff
         require(msg.sender == crossChainRouter, "Access Denied");
 
-        // @> _amount is the amount validated on the SOURCE chain in the SOURCE
-        // @> token's decimals; it is used to borrow and transfer DEST tokens
-        // @> with NO re-scaling for the destination decimals.
-        require(LErc20Interface(_destlToken).borrow(_amount) == 0, "Borrow failed");
+        // FIX: _amount travels in a common 18-decimal unit; rescale it to the destination token's decimals.
+        uint8 destDecimals = IERC20Decimals(_destUnderlying).decimals();
+        uint256 destAmount = destDecimals <= 18 ? _amount / 10 ** (18 - destDecimals) : _amount * 10 ** (destDecimals - 18);
+        require(LErc20Interface(_destlToken).borrow(destAmount) == 0, "Borrow failed");
 
-        IERC20(_destUnderlying).transfer(_borrower, _amount);
+        IERC20(_destUnderlying).transfer(_borrower, destAmount);
     }
```

plus a three-line `IERC20Decimals` interface (`decimals()`) at the end of the file.

**Why it stops the exploit.** The attack relies on the 1_000e18 validated on the 18-decimal source
chain being paid out as 1_000e18 raw units of the 6-decimal destination USDC. With the fix the
router divides by 10^(18-6), so the market lends and the borrower receives 1_000e6 = 1,000 USDC.
The exploit's `excess` is 0 and the sink receives nothing; the market keeps 1_999_999_999_999e9
of its 2_000e18 units instead of losing 1_000e18.

**Provenance.** The finding ([Sherlock #665](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/665))
recommends decimal normalization on the cross-chain borrow path. LEND confirmed it and the issue
links the fix commit `tenfinance/Lend-V2@8df0853`, but that repository is not public, so the
shipped code could not be copied. The Remediation sketch above scales by `srcDecimals` vs
`destDecimals`, which the destination does not know without extending the LayerZero message and
the function's signature. The patch instead defines the relayed amount as an 18-decimal common
unit (the "shared decimals" approach of LayerZero OFTs): the source chain encodes in 18 decimals
and the destination decodes with its own token's decimals. This PoC models only the destination
`CoreRouter`, and its source token already has 18 decimals, so the source-side encoding is the
identity here; in the full protocol `CrossChainRouter` must scale the amount it sends (6-decimal
source → ×10^12) for the mirror case to be fixed as well.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches.sol](patch/src/test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches.sol);
[test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches_patch.sol](test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_overborrowsViaDecimalMismatch` (control, original code) | PASS: 1_000e18 raw units delivered where 1_000e6 were owed (factor 1e12); 999_999_999_999e9 to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: borrower receives exactly 1_000e6, sink 0, market keeps 2_000e18 − 1_000e6 |
| `test_patched_crossChainBorrowPaysDestUnits` (functionality) | PASS: the same 1_000e18 relayed amount pays 1,000 tokens on 6-, 18- and 24-decimal destination tokens; non-router callers still get `Access Denied` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `CoreRouter`. "Go to the fix" stops on the line that turns 1_000e18
into 1_000e6.

## References

- Sherlock 2025-05-lend-audit-contest, issue #665: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/665
- Vulnerable code: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/713372a1ccd8090ead836ca6b1acf92e97de4679/Lend-V2/src/LayerZero/CoreRouter.sol#L195-L205
