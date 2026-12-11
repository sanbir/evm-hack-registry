# ELFI: from-balance is incremented instead of set to the remainder

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-state-transition · vuln/logic/missing-check

> **Reproduction:** local synthetic. The audited `+=` and the call that still passes `amount` are in the playground. No fork and no warp.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | ELFI |
| **Finding** | Sherlock H-4, AuditVault 34766 |
| **Vulnerable code** | `PositionMarginProcess.updateAllPositionFromBalanceMargin` |
| **Harm** | SOL from-balance becomes 1000, twice the fair 500. 500 extra margin is pulled. At 5x that is 2500 of borrowing power. |
| **Chain** | local synthetic |

## TL;DR

A cross-margin close settles 1000 USDC of margin back onto the account's other positions. ETH needs 500. SOL needs 1000. The loop subtracts what each position consumed from `reduceAmount`, but it still calls `updatePositionFromBalanceMargin` with the original `amount`, and that function does `+=`. ETH is incremented by 500. SOL is incremented by the original 1000, so its from-balance is 1000 instead of the 500 that was left. The account pulls 1500. The settlement was 1000. The extra 500 comes out of other liquidity. The control passes the remaining budget and sets the from-balance. SOL is 500 and the pull is 1000.

## The vulnerable code

```solidity
int256 changeAmount = int256(
    updatePositionFromBalanceMargin(
        keys[i],
        originPositionKey.length > 0 && originPositionKey == position.key,
        amount
    )
);
reduceAmount = amount > 0 ? reduceAmount - changeAmount : reduceAmount + changeAmount;

// @> VULN: from-balance is incremented by the original amount. SOL becomes 1000, twice the 500 it should be set to
position.initialMarginInUsdFromBalance +=
    changeAmount * position.initialMarginInUsd / position.initialMargin;
```

The report's fix is to pass `reduceAmount` into `updatePositionFromBalanceMargin` instead of `amount`. The control also sets the from-balance from that remaining budget instead of adding the original amount on top.

## Root cause

`reduceAmount` is only used to decide when to stop the loop. It is not the input to the per-position credit. Each position therefore sizes its `+=` off the full settlement, capped only by its own borrow. Once the first position takes a slice, every later position is still incremented as if the whole settlement were still available.

## Preconditions

Two remaining cross positions share the margin token. ETH: initial margin 500, from-balance 0, borrow 500. SOL: initial margin 1000, from-balance 0, borrow 1000. The closed position's settlement is 1000 and its key is not one of these two. The margin contract holds 1500 USDC: the 1000 settlement plus 500 of other liquidity, which is what the extra credit pulls. `run()` does not warp.

## Attack walkthrough

1. `updateAllPositionFromBalanceMargin(1000)` starts with `reduceAmount = 1000`.
2. ETH is called with `amount = 1000`. Borrow caps the change at 500. `from-balance += 500`. `reduceAmount` becomes 500.
3. SOL is called with `amount = 1000` again, not 500. Borrow is 1000, so the change is 1000. `from-balance += 1000`.
4. SOL's size is 1000. The fair size is the leftover 500. 1000 is 2x 500. Extra margin is 500. At 5x leverage that is 2500 of borrowing power.
5. The account pulls ETH 500 + SOL 1000 = 1500. The fair pull is 1000.

The control passes `reduceAmount`. ETH is set to 500, then the budget is 500, and SOL is set to 500. The pull is 1000 and 500 stays in the contract.

## Diagrams

```mermaid
flowchart TD
    A["Settlement is 1000. ETH borrow 500. SOL borrow 1000"] --> B["ETH is incremented by 500. Remainder is 500"]
    B --> C["VULN: SOL is still passed the original 1000 and does +="]
    C --> D["SOL from-balance becomes 1000, twice the fair 500"]
    D --> E["Extra margin is 500. At 5x that is 2500 of borrow"]
    E --> F["Account pulls 1500. Fair pull is 1000"]
```

## Impact

SOL's balance-backed margin is 1000 instead of 500. The account withdraws 1500 USDC against a 1000 settlement. The other 500 is liquidity that was not part of this close. The same 500, treated as initial margin at 5x, supports 2500 of extra position notional. The control sets SOL to 500 and pays only the 1000 settlement.

## Remediation

Pass `reduceAmount` into `updatePositionFromBalanceMargin`, and write the position's from-balance from that remaining budget. Do not increment it by a change computed from the original settlement.

## Fix

**Pass the remaining reduceAmount, not the original amount, to each position.** The call to
`updatePositionFromBalanceMargin` inside `updateAllPositionFromBalanceMargin` gets one changed
argument: `reduceAmount` instead of `amount`. The `+=` in `updatePositionFromBalanceMargin` stays;
only two comments next to it are reworded. Storage layout and interface are unchanged.

```diff
                     updatePositionFromBalanceMargin(
                         keys[i],
                         originPositionKey.length > 0 && originPositionKey == position.key,
-                        amount
+                        reduceAmount // FIX: credit only what is left of the settlement, not the original amount
                     )
                 );
                 reduceAmount = amount > 0 ? reduceAmount - changeAmount : reduceAmount + changeAmount;
```

**Why it stops the exploit.** The over-credit comes from SOL being offered the original 1000 after
ETH had already taken 500 of it. With the fix ETH is offered 1000 and takes its 500 borrow, then
SOL is offered the remaining 500 and takes `min(500, 1000) = 500`. SOL's from-balance is 500, not
1000, so the run's `require(solSize == SOL_MARGIN, "SOL was not doubled")` reverts and the whole
run rolls back: nothing is pulled and the book keeps its 1500 USDC. Applying the same 1000
settlement to the patched book directly sets ETH and SOL to 500 each and `pullCreditedMargin` pays
exactly 1000, leaving the other 500 in the contract.

**Provenance.** This is the Sherlock H-4 recommendation
([judging issue #35](https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/35)),
applied verbatim. The ELFI team marked the issue fixed in `0xCedar/elfi-perp-contracts` PR #13 and
the Lead Senior Watson signed off, but that repository is not public, so the shipped diff could not
be compared. The Remediation section above (and the PoC's control test) also turns the `+=` into a
plain set; the recommendation does not, and the patch keeps `+=`: once the input is capped by the
remaining budget, adding is correct, and a set would erase a position's existing from-balance on a
later settlement.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i.sol](patch/src/test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i.sol);
[test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i_patch.sol](test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sol_from_balance_is_double_and_extra_margin_is_pulled` (control, original code) | PASS: SOL from-balance 1000 (fair 500), extra margin 500, 1500 withdrawn |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `SOL was not doubled`; book keeps 1500 USDC; the same settlement sets ETH 500 and SOL 500 and pays 1000 |
| `test_patched_settlementsCreditRemainingBorrow` (functionality) | PASS: settlements of 300 and 900 credit ETH 300 + 200 and SOL 700; the origin position is skipped; a final 1000 tops SOL up by only its 300 borrow; 1500 paid in total |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed book. "Go to the fix" stops on the call for SOL, which now passes the
remaining 500.

## How to reproduce

```bash
cd 34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i_exp
forge test -vv
```

The forge log shows `SOL size: 1000000000000000000000`, `fair SOL: 500000000000000000000`, `extra margin: 500000000000000000000`, `withdrawn: 1500000000000000000000`. The control pays `1000000000000000000000` and sets SOL to `500000000000000000000`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i.md
- Sherlock judging: https://github.com/sherlock-audit/2024-05-elfi-protocol-judging/issues/35
- Reviewed tree: https://github.com/sherlock-audit/2024-05-elfi-protocol/blob/8a1a01804a7de7f73a04d794bf6b8104528681ad/elfi-perp-contracts/contracts/process/PositionMarginProcess.sol
