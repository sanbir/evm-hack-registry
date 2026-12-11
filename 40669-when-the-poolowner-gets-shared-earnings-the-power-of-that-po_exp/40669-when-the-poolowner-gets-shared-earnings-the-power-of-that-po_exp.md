# Goat Tech — shared earnings leave that pool's fs stale

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Goat Tech |
| **Finding** | Cantina, March 2024, AuditVault 40669 |
| **Vulnerable code** | `shareCommission` moves earnings and does not call `_reCalFs` |
| **Harm** | The owner is paid 100. The fair payout on the updated fs is 150. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`fs = earning balance / maxEarning`, and pool power is derived from `fs`. `fs` is cached. `shareCommission` can transfer a sponsor share onto the pool owner, which changes that balance, and it never refreshes the cache.

The report's example: balance 100, max earning 200, so `fs = 0.5`. The owner then receives 50. `fs` should be `150/200 = 0.75` and stays `0.5`. A pot of 200 pays `200 * 0.5 = 100` instead of `200 * 0.75 = 150`.

Hundredths are the stored unit: 50 and 75.

## The vulnerable code

`shareCommission` is the audited shape. The sponsor receives `sAmount`. `_reCalFs` is not called for the sponsor or the payer.

```solidity
if (sAmount > 0) {
    _transfer(account_, sponsor, sAmount);
}
sharedA[account_] = balanceOf[account_];

function _transfer(address from, address to, uint256 amount) internal {
    // @> VULN: shared earnings change balances here and fs is not recomputed.
    balanceOf[from] -= amount;
    balanceOf[to] += amount;
}
```

`_reCalFs` is what a stake or withdraw would have run:

```solidity
function _reCalFs(address account_) internal {
    uint256 maxEarning = maxEarningOf[account_];
    uint256 earning = balanceOf[account_];
    fsOf[account_] = earning * SCALE / maxEarning;
}
```

The fix is a public wrapper, which is what Goat added:

```solidity
function reCalFs(address poolOwner_) external {
    _reCalFs(poolOwner_);
}
```

## Root cause

`fs` is an input to power and it is stored, not derived at payout. The writers that change `balanceOf` or `maxEarningOf` outside the stake and withdraw paths do not update it. A commission transfer is one of those writers. The owner's power stays at the pre-commission value until somebody stakes or withdraws in that pool.

## Preconditions

The pool owner is the sponsor of an account that has unshared earnings, and `maxEarning` is already above the post-commission balance so the ratio changes rather than the cap moving with the balance. The report uses 100, 200, and a 50 credit. No second block.

## Attack walkthrough

1. The owner is configured at balance 100, sharedA 100, max earning 200. Stored fs is 50.
2. The payer is configured at balance 50, sharedA 0. Pending commission is 50, and `getSponsorPart` gives all 50 to the owner.
3. `shareCommission` transfers 50. The owner's balance is 150. max earning is still 200. Stored fs is still 50.
4. The live ratio is `150 * 100 / 200 = 75`.
5. `claim` pays `200 * 50 / 100 = 100`.
6. The fair payout is `200 * 75 / 100 = 150`.

Control calls `reCalFs` after the commission. Stored fs becomes 75 and the same pot pays 150.

## Diagrams

```mermaid
flowchart TD
    A["Owner fs is 100 over 200, which is 0.5"] --> B["shareCommission transfers 50 to the owner"]
    B --> C["VULN: balance is 150 and fs is not recomputed"]
    C --> D["Stored fs stays 50 instead of 75"]
    D --> E["A pot of 200 pays 100"]
    E --> F["Fair payout on fs 0.75 is 150"]
```

## Impact

The pool is paid 100 reward units on a stale fs of 0.5. The fs after the 50 credit is 0.75, and that payout is 150. The owner is short 50 on this pot, and every later distribution that reads the cache repeats the same stale power until the pool stakes or withdraws.

## Remediation

Call `_reCalFs` for the sponsor and the payer at the end of `shareCommission`, or expose the public `reCalFs` Goat added and invoke it before a pool is paid.

## Fix

**Recompute fs for the sponsor and the payer inside shareCommission.** `shareCommission` calls
`_reCalFs(sponsor)` right after the commission is credited and `_reCalFs(account_)` after the
payer's `maxEarning` update. The storage layout and the interface are unchanged, and the public
`reCalFs` wrapper stays as it is.

```diff
         (sponsor, sAmount) = getSponsorPart(account_, amount);
         if (sAmount > 0) {
             _transfer(account_, sponsor, sAmount);
+            _reCalFs(sponsor); // FIX: the sponsor's earning changed, refresh its fs now
         }
         sharedA[account_] = balanceOf[account_];
         if (sharedA[account_] > maxEarningOf[account_]) {
             maxEarningOf[account_] = sharedA[account_];
         }
+        _reCalFs(account_); // FIX: the payer's balance (and maybe maxEarning) changed too
     }
 
     function _transfer(address from, address to, uint256 amount) internal {
-        // @> VULN: shared earnings change balances here and fs is not recomputed.
+        // Shared earnings change balances here; shareCommission refreshes fs for both sides.
         balanceOf[from] -= amount;
         balanceOf[to] += amount;
     }
```

**Why it stops the exploit.** The harm needs the cached fs to lag the balance: the owner is at
150/200 after the 50 credit but still stored at 50 hundredths when the pot is paid. With the fix
the credit and the refresh happen in the same call, so the owner's fs is 75 before anything can
read it. The run's check that fs stayed at the stale 50 reverts with `fs stayed 0.5`, the whole
run is rolled back and no reward is minted on the stale power. The same pot of 200 now pays 150
without anyone calling `reCalFs`.

**Provenance.** Cantina finding 3.1.6 (cccz, [report](https://cdn.cantina.xyz/reports/cantina_competition_goat_mar2024.pdf))
recommends wrapping `_reCalFs` in a public function so anyone can refresh a pool's fs. Goat
answered "correct. fixed" and added exactly that wrapper, `reCalFs(poolOwner_)`. The PoC's
`EarningBook` already has the wrapper (the control test uses it), and it only helps when
someone calls it before a payout, so it does not change this run. The code fix here is ours: the
function that moves the earnings refreshes the cached fs of both accounts it changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po.sol](patch/src/test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po.sol);
[test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po_patch.sol](test/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stale_fs_pays_the_wrong_reward` (control, original code) | PASS: stored fs 50, fair fs 75, paid 100 instead of 150 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fs stayed 0.5`; 0 reward minted; replaying the steps, `shareCommission` leaves the owner's fs at 75 |
| `test_patched_commissionRefreshesFsAndPaysFairly` (functionality) | PASS: owner fs 75 and payer fs 0 after the commission, `claim` pays 150 with no manual `reCalFs`, the public `reCalFs` still works |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed book. "Go to the fix" stops on the `_reCalFs(sponsor)` call that
refreshes the owner's fs right after the credit.

## How to reproduce

```bash
cd 40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40669-when-the-poolowner-gets-shared-earnings-the-power-of-that-po.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_goat_mar2024.pdf
