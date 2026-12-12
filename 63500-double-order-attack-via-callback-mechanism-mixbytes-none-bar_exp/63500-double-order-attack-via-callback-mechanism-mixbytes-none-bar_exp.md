# Barter DAO: A malicious taker re-enters swap() for a second same-maker order sharing the same takerTok

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar.md -->

## Root cause

A malicious taker re-enters swap() for a second same-maker order sharing the same takerToken during the callback; that single payment satisfies the first order's post-callback balance-delta check too, so the taker collects makerToken from both orders while paying takerToken for only one — netting 100 STOLEN-MAKER (order #1's makerToken) for free while the maker is robbed of one full order.

```solidity
            order.takerToken.balanceOf(address(order.maker));

        // Check that callback provided enough tokens
        if (balanceAfter < balanceBefore + actualTakerAmount) { // @> post-callback balance-delta check with NO reentrancy guard: a concurrent same-maker order paying the SHARED takerToken satisfies this order's check too
            revert ReceivedLessThanMinReturn(
                balanceAfter,
```

## Why it's exploitable here

A malicious taker re-enters swap() for a second same-maker order sharing the same takerToken during the callback; that single payment satisfies the first order's post-callback balance-delta check too, so the taker collects makerToken from both orders while paying takerToken for only one — netting 100 STOLEN-MAKER (order #1's makerToken) for free while the maker is robbed of one full order.

## Attack path

```mermaid
flowchart TD
  S0["Pay maker token to taker"]
  S1["Determine taker amount owed"]
  S2["Contract-wide balance-delta check"]
  S3["Revert on underpayment"]
  S4["Expected post-swap balance"]
  H["A malicious taker re-enters swap() for a second same-maker order shari"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4e4…`:

1. **L119** — Pay maker token to taker: Sends the maker's tokens to the taker up front, before the taker callback — so both orders pay out before payment is checked.
2. **L124** — Determine taker amount owed: Selects what the taker must pay for this order — the partial `filledtakerAmount` or the full `takerAmount`.
3. **L136** — Contract-wide balance-delta check: Root cause: payment is verified by a whole-contract balance delta, not per order, so one re-entrant deposit satisfies two orders' checks at once.
4. **L137** — Revert on underpayment: Reverts if the measured balance increase falls short — but one shared payment passes both orders, so this never fires.
5. **L139** — Expected post-swap balance: The threshold the contract balance must reach; being a global snapshot, the double-order payment gets double-counted against it.
6. **L147** — Minimal reentrancy guard: Setup: a stripped reentrancy guard is defined, yet the taker re-enters `swap()` on a DIFFERENT order, a path this guard does not cover.
7. **L155** — Guard status check: The guard requires `_status == 1`; the double-order attack succeeds through the balance-delta flaw, not by evading this check.

## Fix

**Have the taker pay the vault and check the vault's own balance.** `swap()` no longer compares
the maker's `takerToken` balance before and after the callback. The callback must pay the vault
itself; `swap()` then checks that the vault holds at least this order's `actualTakerAmount` and
forwards that balance to the maker. Nothing else changes: no new state, same `swap()` signature,
same error. This is the fix Barter shipped (superposition-contract commit
`700d532`, marked "Fixed in" by [MixBytes](https://github.com/mixbytes/audits_public/blob/master/Barter%20DAO/Superposition/README.md#1-double-order-attack-via-callback-mechanism)).

```diff
         // pull the taker's takerToken payment back to the maker.
         order.makerToken.transferFrom(order.maker, msg.sender, order.makerAmount);
 
-        // ── VERBATIM vulnerable core: SuperpositionVault.sol L141-L148 ──────────
+        // ── PATCHED core: the taker pays the VAULT (Barter fix 700d532) ────────
         uint256 actualTakerAmount =
             filledtakerAmount < order.takerAmount ?
             filledtakerAmount : order.takerAmount;
 
-        uint256 balanceBefore =
-            order.takerToken.balanceOf(address(order.maker));
+        // FIX: no maker-balance snapshot. The callback must pay this vault, so
+        // only tokens this very swap() holds can count as this order's payment.
 
         ISuperpositionCallback(msg.sender).superpositionCallback(
                 order, actualTakerAmount, callback);
 
-        uint256 balanceAfter =
-            order.takerToken.balanceOf(address(order.maker));
+        uint256 balance =
+            order.takerToken.balanceOf(address(this));
 
         // Check that callback provided enough tokens
-        if (balanceAfter < balanceBefore + actualTakerAmount) { // @> post-callback balance-delta check with NO reentrancy guard: a concurrent same-maker order paying the SHARED takerToken satisfies this order's check too
+        if (balance < actualTakerAmount) { // FIX: the vault's own takerToken balance must cover this order; a payment made to the maker (or swept by another order's swap) does not count
             revert ReceivedLessThanMinReturn(
-                balanceAfter,
-                balanceBefore + actualTakerAmount
+                balance,
+                actualTakerAmount
             );
         }
-        // ────────────────────────────────────────────────────────────────────────
+        require(order.takerToken.transfer(order.maker, balance), "TRANSFER_FAILED"); // FIX: forward what this order collected to the maker
     }
 }
 
```

**Why it stops the exploit.** The attack relies on one payment counting for two orders: the
100 TAKER paid inside order #2's callback raised the maker's balance, and order #1's check read
that same balance. With the fix, each `swap()` counts only tokens the vault holds when it checks.
The unchanged `MaliciousTaker` pays order #2's 100 TAKER straight to the maker, so order #2's
`swap()` finds 0 TAKER in the vault and reverts with `ReceivedLessThanMinReturn(0, 100e18)`. The
revert unwinds order #1 as well: the attacker gets 0 STOLEN-MAKER, the maker keeps both orders'
100 STOLEN-MAKER and 100 MAKER2, and the taker keeps its 100 TAKER. Paying the vault instead does
not help either: order #2's `swap()` forwards those 100 TAKER to the maker before it returns, so
order #1 finds the vault empty and reverts the same way (`test_patched_adaptedAttackPayingVaultBlocked`).

**Provenance.** MixBytes lists the finding as fixed in commit
`700d53240381c6757d7374bf50e789b545c44494`; the repository is deleted, but MixBytes names the
deployment of that commit, SuperpositionVault `0x8c649e9378fb6707b014714314d4e15ac297a6bf` on Ethereum (verified source).
Its `swap()` reads `takerToken.balanceOf(address(this))` after the callback, reverts
`ReceivedLessThanMinReturn(balance, actualTakerAmount)` if it is short, then `safeTransfer`s the
balance to the maker; the latest deployment (`0x69355223a0ce30aee41d353387c3082e5aafc4da`)
keeps this. MixBytes had recommended pulling both legs with `safeTransferFrom()` at the end of
`swap()` plus a `nonReentrant` modifier, which is what this PoC's `SuperpositionVaultFixed` control
models; Barter shipped the vault-balance check instead and added no reentrancy guard, so the patch
follows the shipped code. One deviation: the deployed vault forwards `balance - 1` (it keeps 1 wei
of each token as a gas optimization); the patch forwards the whole balance, which does not affect
the fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar.sol](patch/src/test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar.sol);
[test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar_patch.sol](test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_doubleFill_stealsMakerTokenForFree` (control, original code) | PASS: 100 STOLEN-MAKER delivered to the attacker; the maker gave away both orders' tokens for 100 TAKER |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ReceivedLessThanMinReturn(0, 100e18)`; attacker 0 STOLEN-MAKER, maker keeps 100 STOLEN-MAKER and 100 MAKER2 |
| `test_patched_adaptedAttackPayingVaultBlocked` (attacker pays the vault for order #2) | PASS: reverts with `ReceivedLessThanMinReturn(0, 100e18)`; nothing moves |
| `test_patched_honestFillsSettle` (functionality) | PASS: two fills paid to the vault; the taker gets 100 of each maker token, the maker 200 TAKER, the vault keeps 0 |
| `test_patched_nestedFillPayingBothSettles` (functionality) | PASS: a nested fill that pays for both orders still settles; the maker gets 200 TAKER |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on order #2's check of the vault's own
balance, which now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A malicious taker re-enters swap() for a second same-maker order sharing the same takerToken during the callback; that single payment satisf**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
