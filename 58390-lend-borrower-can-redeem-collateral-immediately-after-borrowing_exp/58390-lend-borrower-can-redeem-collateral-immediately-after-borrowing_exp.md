# Lend: borrower can redeem collateral immediately after a cross-chain borrow

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `borrowCrossChain` body is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L113C5-L154 -->

## Root cause

In [`Lend-V2/src/LayerZero/CrossChainRouter.sol#L113`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L113), `borrowCrossChain()` adds collateral tracking and snapshots the current collateral into the LayerZero message, then fires the borrow — **without locking the collateral on the source chain**. The vulnerable body is reproduced verbatim:

```solidity
function borrowCrossChain(uint256 _amount, address _borrowToken, uint32 _destEid) external payable {
    // ... validations ...
    // Then adding collateral tracking on source chain
    lendStorage.addUserSuppliedAsset(msg.sender, _lToken);

    if (!isMarketEntered(msg.sender, _lToken)) {
        enterMarkets(_lToken);
    }

    // Get current collateral amount for the LayerZero message
    (, uint256 collateral) =
        lendStorage.getHypotheticalAccountLiquidityCollateral(msg.sender, LToken(_lToken), 0, 0);

    // Send message to destination chain with verified sender
@>  _send(_destEid, _amount, 0 /* borrowIndex */, collateral, msg.sender, destLToken, address(0), _borrowToken, ContractType.BorrowCrossChain);
}
```

Because no lock is placed and the pending borrow is not recorded on the source chain, the user can immediately call `redeem()` on the source chain — the liquidity check sees no debt and releases all collateral. When the LayerZero message lands on the destination chain, the borrow is authorized against the **stale** collateral snapshot and pays out.

## Why it's exploitable here

1. The attacker supplies 100e18 collateral on Chain A.
2. The attacker calls `borrowCrossChain(75e18, ...)`. The current collateral (100e18) is snapshotted into the message; no lock is set.
3. The attacker immediately `redeem()`s all 100e18 collateral on Chain A — the pending cross-chain borrow is unrecorded, so the liquidity check passes.
4. The message lands on Chain B and authorizes the 75e18 borrow against the stale snapshot. The attacker keeps the full collateral **and** the borrowed funds — an entirely unbacked position that drains the destination pool.

## Attack path

```mermaid
flowchart TD
  S0["Resolve source collateral token"]
  S1["Enter collateral market"]
  S2["Snapshot collateral, set no lock"]
  S3["Fire cross-chain borrow"]
  S4["Forward the verified sender"]
  H["Redeem all collateral, then borrow pays out against stale snapshot"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8f111d8b…`:

1. **L364** — Resolve source collateral token: Resolves the source-chain lToken for the collateral the pending cross-chain borrow will draw against.
2. **L376** — Enter collateral market: Ensures the borrower has entered the collateral market before the cross-chain borrow message is sent.
3. **L382** — Snapshot collateral, set no lock: Root cause: snapshots current collateral into the message but sets NO source-chain lock, so the position stays fully redeemable.
4. **L389** — Fire cross-chain borrow: Sends the borrow to the destination chain carrying the pre-redeem snapshot; the pending debt is recorded nowhere on the source chain.
5. **L391** — Forward the verified sender: The borrower is forwarded as the verified sender used for the destination-chain borrow authorization.
6. **L396** — Tag as cross-chain borrow: Marks the message as a cross-chain borrow; delivery on Chain B later pays out against the stale collateral snapshot after the attacker has redeemed everything.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **supply 100e18, borrow 75e18 cross-chain, redeem 100e18 — the attacker keeps its full collateral AND the borrowed funds**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Lock the source-chain collateral behind a pending cross-chain borrow.** `borrowCrossChain()` now
records the amount it sends as a pending cross-chain borrow in `LendStorage`, and
`getHypotheticalAccountLiquidityCollateral()` counts pending borrows next to recorded ones. Storage
gets one new mapping, appended after the existing ones, plus a setter; no other state, function or
interface changes. Two comments that described the bug are updated.

```diff
     mapping(address => mapping(address => uint256)) public borrowShares; // user => lToken => recorded debt
+    mapping(address => mapping(address => uint256)) public pendingCrossChainBorrow; // FIX: user => collateral lToken => borrow in flight
 
+    // FIX: lock collateral for a cross-chain borrow that has been sent but not yet settled
+    function addPendingCrossChainBorrow(address user, address lToken, uint256 amount) external {
+        pendingCrossChainBorrow[user][lToken] += amount;
+    }
+
             sumBorrowed += (borrowShares[account][assets[i]] * PRICE) / 1e18;
+            sumBorrowed += (pendingCrossChainBorrow[account][assets[i]] * PRICE) / 1e18; // FIX: pending cross-chain borrow
         }
 
-        require(collateral >= borrowed, "Insufficient liquidity"); // NB: pending cross-chain borrow is not recorded, so `borrowed` is understated and the full collateral redemption passes
+        require(collateral >= borrowed, "Insufficient liquidity"); // FIX: `borrowed` now includes the pending cross-chain borrow
 
         (, uint256 collateral) = lendStorage.getHypotheticalAccountLiquidityCollateral(msg.sender, LToken(_lToken), 0, 0);
+
+        // FIX: lock the source collateral behind this borrow until it settles, so redeem() cannot release it
+        lendStorage.addPendingCrossChainBorrow(msg.sender, _lToken, _amount);
 
         // Send message to destination chain with verified sender
         // borrowIndex of 0 initially - will be set correctly on dest chain
         _send(
             _destEid,
             _amount,
-            0, // Initial borrowIndex, will be set on dest chain // @> VULN: fires the cross-chain borrow with the pre-redeem collateral snapshot and sets NO lock on the source-chain collateral, so redeem() still succeeds
+            0, // Initial borrowIndex, will be set on dest chain
```

**Why it stops the exploit.** The attack needs `redeem()` to release all 100e18 of collateral while
the 75e18 borrow is still in flight. With the fix, `borrowCrossChain()` records the 75e18 as pending
before the message goes out, so `redeem(100e18)`'s liquidity check sees 0 collateral left against
75e18 borrowed and reverts with `Insufficient liquidity`. The revert unwinds the whole run: the
message is never delivered, the attacker receives no borrowed USD and the Chain B pool keeps its
1000e18. Collateral not needed to back the pending borrow can still be redeemed.

**Provenance.** The report's mitigation is to add a flag in `lendStorage` that locks collateral
when a cross-chain borrow is initiated ([Sherlock issue #909](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/909)).
The sponsor confirmed the issue and linked a fix commit in `tenfinance/Lend-V2`, but that repository
is private (the commit returns 404), so the shipped code could not be inspected. The patch implements
the recommended lock as a pending-borrow amount that the liquidity check counts, which locks exactly
the collateral backing the in-flight borrow instead of the whole position. The PoC models no
settlement message back to the source chain; in the protocol the pending amount would be cleared
when the borrow is recorded there. The new setter is unrestricted, like the other `LendStorage`
setters of this model; in the protocol it belongs behind `LendStorage`'s authorized-caller check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing.sol](patch/src/test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing.sol);
[test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing_patch.sol](test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeemAfterCrossChainBorrow_drainsPool` (control, original code) | PASS: 100e18 collateral redeemed on Chain A and 75e18 borrowed on Chain B, profit 75e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Insufficient liquidity`; Chain B pool keeps 1000e18, attacker gets 0 USD |
| `test_patched_redeemFreeCollateralAndBorrowStillWork` (functionality) | PASS: a supplier with no borrow redeems all 50e18; a borrower with a pending 30e18 borrow cannot redeem 61e18 of 100e18, can redeem 60e18, and the 30e18 borrow still pays out on Chain B |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new line in `borrowCrossChain()`
that records the 75e18 as a pending borrow.
