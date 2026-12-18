# Y2K Carousel: rolling a winning epoch burns the winnings

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-accounting

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline with only `forge-std`. No fork, no cheatcodes in the replayed path. Full trace: [output.txt](output.txt). PoC: [test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_exp.sol](test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.md -->
<!-- date: 2023-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a depositor who won the previous epoch and rolls it forward is paid only the original deposit. The winnings stay in the vault and can no longer be withdrawn. |
| **Protocol** | Y2K Finance — Earthquake `Carousel` (v2 rollover queue) |
| **Vulnerable code** | `Carousel.mintRollovers` — burns `queue.assets` shares, then remints `queue.assets - relayerFee` instead of `entitledShares` |
| **Bug class** | Winning payout dropped on rollover |
| **Finding** | Sherlock — Y2K, 2023-03 · #18536 / H-4 · reporter **iglyx** (and 20 co-finders) |
| **Report** | [sherlock-audit/2023-03-Y2K-judging#163](https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/163) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.md) |
| **Status** | Audit finding. Sponsor agreed. Reproduced here as a local synthetic. The control remints `entitledShares` and the depositor keeps the winnings. |
| **Compiler** | solc 0.8.27, cancun, via_ir |

This is an **audit finding**, not a historical on-chain incident. The synthetic keeps the blamed `mintRollovers` statements: `previewWithdraw`, the burn of `queue.assets`, and `assetsToMint = queue.assets - relayerFee`.

---

## TL;DR

1. A depositor puts **1,000 ether** into epoch 1. The epoch resolves as a win: `claimTVL` is **1,500 ether**, so `previewWithdraw` entitles that deposit to **1,500 ether**.
2. The depositor calls `enlistInRollover` for the original **1,000 ether** of shares.
3. `mintRollovers` burns those 1,000 shares. It then mints only `1,000 - 1` ether into the next epoch (the deposit minus a 1 ether relayer fee).
4. Withdraw on the next epoch pays **999 ether**. Withdraw on epoch 1 pays **0** because the shares are gone.
5. **500 ether** of previous-epoch winnings sit in the vault with nobody able to claim them.
6. The fixed rollover mints `entitledShares - relayerFee` (**1,499 ether**). The same depositor keeps the 500 ether winnings and the vault is left empty.

---

## The vulnerable code

`Carousel.mintRollovers` (the blamed lines, reduced from the audited function):

```solidity
uint256 entitledShares = previewWithdraw(
    queue[index].epochId,
    queue[index].assets
);
// mint only if user won epoch he is rolling over
if (entitledShares > queue[index].assets) {
    _burn(
        queue[index].receiver,
        queue[index].epochId,
        queue[index].assets
    );
    // @> VULN: remints the original deposit minus fee, not entitledShares
    uint256 assetsToMint = queue[index].assets - relayerFee;
    _mintShares(queue[index].receiver, _epochId, assetsToMint);
}
```

`withdraw` on a resolved epoch pays `previewWithdraw` (the entitled amount). Rollover burns the same shares but remints only the queued deposit. After the burn there is no balance left to withdraw the difference.

The control uses the same burn and the same fee, and changes one assignment:

```solidity
uint256 assetsToMint = entitledShares - relayerFee;
```

---

## Root cause

`enlistInRollover` stores the depositor's **share amount** (`queue.assets`), which for this vault is the original deposit. On a winning epoch `previewWithdraw` scales that amount by `claimTVL / finalTVL`, so the shares are worth more than `queue.assets`. `mintRollovers` reads `entitledShares` only to decide whether the user won. The amount it actually mints is `queue.assets - relayerFee`. Burning `queue.assets` then destroys the only claim on the surplus.

Emissions are not the bug. The audited function does transfer emission tokens out when it burns emission shares. The underlying winning payout is what never gets reminted.

## Preconditions

- The previous epoch is resolved and the depositor won (`entitledShares > queue.assets`).
- `queue.assets` covers `relayerFee`, so the rollover is not skipped.
- The depositor enlisted the deposit they want to roll, which is the normal path.

## Attack walkthrough

Numbers from the passing test:

| Step | Vault EQ balance | Depositor EQ balance | What happened |
|---|---|---|---|
| Deposit 1,000 | 1,000 | 0 | Epoch 1 shares = 1,000 |
| Win of 500 pulled in | 1,500 | 0 | Entitled value = 1,500 |
| `mintRollovers` | 1,499 | 0 | Burns epoch-1 shares, mints 999 epoch-2 shares, pays 1 ether fee to the relayer |
| Withdraw epoch 2 | 500 | 999 | Pays the reminted shares 1:1 |
| Withdraw epoch 1 | 500 | 999 | Share balance is 0, payout is 0 |

The **500 ether** left in the vault is the previous-epoch winnings. The control pays the depositor **1,499 ether** and leaves **0** in the vault. Difference versus the buggy payout: **500 ether** preserved.

## Diagrams

```mermaid
flowchart TD
    A["Depositor locks 1000 ether in epoch 1"] --> B["Epoch resolves won and claim value is 1500 ether"]
    B --> C["enlistInRollover stores the original 1000 ether"]
    C --> D["mintRollovers burns those 1000 previous-epoch shares"]
    D --> E["VULN remints 999 ether instead of the 1500 ether entitled"]
    E --> F["Epoch 2 withdraw pays only 999 ether"]
    F --> G["Epoch 1 withdraw pays 0 and 500 ether stays stuck"]
```

## Impact

The depositor loses **500 ether** of winnings they were already entitled to. A direct `withdraw` of the same 1,000 shares would have paid 1,500 ether. Rolling over pays 999 ether and leaves the 500 ether claimless inside `Carousel`. Every winning rollover underpays by `entitledShares - queue.assets`, independent of the relayer fee. The fee is still paid. The winnings are not.

## PoC

```bash
cd 18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_exp
forge test -vv
```

`test_exploit_user_loses_previous_epoch_winnings` asserts the vault still holds 500 ether and the depositor holds 999 ether. `test_control_preserves_previous_epoch_winnings` asserts the fixed mint pays 1,499 ether and the vault holds 0. The preserved amount is exactly the 500 ether winnings.

## Remediation

Remint the entitled payout, not the raw queued deposit. Subtract the relayer fee from `entitledShares` so the fee is still paid and the winnings roll forward:

```diff
- uint256 assetsToMint = queue[index].assets - relayerFee;
+ uint256 assetsToMint = entitledShares - relayerFee;
  _mintShares(queue[index].receiver, _epochId, assetsToMint);
```

That is the direction of [Y2K-Finance/Earthquake#125](https://github.com/Y2K-Finance/Earthquake/pull/125). If winnings should not roll, burn only the fraction of shares that corresponds to `queue.assets` after the win, and leave the rest withdrawable. Do not burn the full claim and then mint the pre-win amount.

## Fix

**Burn only the shares worth the original deposit when rolling a winning epoch.** `mintRollovers`
computes `originalDepositValue`, the queued shares minus the winnings converted back into shares,
and burns only that. The deposit still rolls forward as `queue.assets - relayerFee`. A view helper,
`previewAmountInShares` (the inverse of `previewWithdraw`), is added at the end of the contract.
Nothing else changes: same storage layout, same existing functions. This is the fix Y2K shipped
([Y2K-Finance/Earthquake#125](https://github.com/Y2K-Finance/Earthquake/pull/125)).

```diff
                     lastEntitledShares = entitledShares;
-                    // @note we know shares were locked up to this point
+                    uint256 originalDepositValue = queue[index].assets - previewAmountInShares(queue[index].epochId, entitledShares - queue[index].assets); // FIX: shares worth the original deposit
                     _burn(
                         queue[index].receiver,
                         queue[index].epochId,
-                        queue[index].assets
+                        originalDepositValue // FIX: burn only those shares; the shares holding the winnings stay withdrawable
                     );
-                    // @> VULN: remints the original deposit minus fee, not entitledShares, so previous-epoch winnings are dropped
+                    // FIX: the original deposit (minus fee) rolls forward; withdraw on the old epoch still pays the winnings
                     uint256 assetsToMint = queue[index].assets - relayerFee;
 ...
     function _mintShares(address to, uint256 id, uint256 amount) internal {
         balanceOf[to][id] += amount;
     }
+
+    /// FIX: converts an asset amount of a resolved epoch back into shares (inverse of previewWithdraw).
+    function previewAmountInShares(uint256 _id, uint256 _assets) public view returns (uint256 entitledShareAmount) {
+        if (claimTVL[_id] != 0) {
+            entitledShareAmount = _assets * finalTVL[_id] / claimTVL[_id];
+        } else {
+            entitledShareAmount = 0;
+        }
+    }
 }
```

**Why it stops the exploit.** The harm came from burning all 1,000 epoch-1 shares while reminting
only the 1,000 ether deposit. With the fix, the 500 ether of winnings convert to
`500 * 1,000 / 1,500` = 333.33 ether of shares, so only 666.67 ether of shares (worth exactly the
1,000 ether deposit) are burned. The depositor still gets 999 ether from epoch 2, and the 333.33
ether of shares left in epoch 1 now withdraw for 499.999999999999999999 ether (1 wei lost to
rounding down). The run's check that the old epoch pays 0 (`require(oldEpochPayout == 0)`) reverts
with `old epoch paid`, and the whole run is rolled back. Replaying the same sequence on the patched
`Carousel`, the depositor receives 1,499 ether in total and at most 1 wei stays in the vault, not 500 ether.

**Provenance.** Y2K's fix for Sherlock issue #163: commit
[413b28a](https://github.com/Y2K-Finance/Earthquake/commit/413b28ac36efbbd439fab670686d349664b977f0)
introduced `originalDepositValue`, and commit
[3732a70](https://github.com/Y2K-Finance/Earthquake/pull/125/commits/3732a7075348e87da612166dd060bfd8dd742ecb)
gave it its final form (`shares - previewAmountInShares(epochId, entitledAmount - shares)`) after
the Sherlock judge flagged an underflow in the first version. The patch adopts only that part. The
rest of the PR (renaming the queue's `assets` to `shares`, a different relayer-fee skip condition,
emission-token changes) belongs to other findings or to code the synthetic leaves out. The helper
uses the synthetic's plain floor arithmetic in place of `mulDivDown`. The Remediation section above
calls "remint `entitledShares - relayerFee`" the direction of PR #125. That is the other option the
recommendation lists. The PR does not roll the winnings: it burns only the deposit's share of the
position and leaves the winnings withdrawable in the old epoch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.sol](patch/src/test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.sol);
[test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_patch.sol](test/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_user_loses_previous_epoch_winnings` (control, original code) | PASS: depositor receives 999 ether, old epoch pays 0, 500 ether stuck in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `old epoch paid`; replayed, epoch 2 pays 999 ether, epoch 1 pays 499.999999999999999999 ether, vault keeps 1 wei |
| `test_patched_largeWinRolloverPaysEverything` (functionality) | PASS: a 3x win (claim 3,000 on 1,000) rolls 999 ether and leaves the 2,000 ether winnings withdrawable, no underflow |
| `test_patched_withdrawAndNonWinningUnchanged` (functionality) | PASS: plain withdraw still pays 1,500 ether; a non-winning epoch is neither burned nor rolled |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `Carousel`. "Go to the fix" stops on the burn that now takes only the
shares worth the deposit.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/18536-h-4-when-rolling-over-user-will-lose-his-winnings-from-previ.md
- Sherlock judging issue: https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/163
- Audited `mintRollovers`: https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol#L361-L459
- Fix PR: https://github.com/Y2K-Finance/Earthquake/pull/125
