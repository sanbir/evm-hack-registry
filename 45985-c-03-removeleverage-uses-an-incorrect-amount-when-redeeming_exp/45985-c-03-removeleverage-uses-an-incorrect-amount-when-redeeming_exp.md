# Self-lending deleverage redeems leftover pods and leaves 980 pair shares unpaid

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 980 lending-pair shares never redeemed. 10 of 990 borrow tokens come back and the debt stays open |
| **Vulnerable contract** | `LeverageManager._acquireBorrowTokenForRepayment` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `redeem` is given leftover pods instead of the pair shares the swap minted |

## TL;DR

Removing leverage on a self-lending pod swaps pods for lending-pair shares, then must redeem those shares for the borrow token. `_swapPodForBorrowToken` returns the pods that were not spent. The next line passes that remainder into `LendingPair.redeem`. A 1000 pod position that needs 990 borrow tokens spends 990 pods, mints 990 shares, and redeems 10. 980 shares stay on the manager, 10 borrow tokens come back, and the 990 debt stays open. The user receives nothing. The control redeems `pair.balanceOf` and the user receives 990.

## Background

Pashov Audit Group's 16 November 2024 Peapods review, finding C-03. `_acquireBorrowTokenForRepayment` handles the shortfall when the paired token from an unwind is not enough to repay. For a self-lending pod it swaps the pod into the lending pair and redeems. The return value of the swap is remaining pods, not the shares received, and that value is then overwritten with whatever `redeem` returns.

## The vulnerable code

```solidity
_podAmtRemaining =
    _swapPodForBorrowToken(address(pod), address(pair), _podAmtReceived, _borrowAmtNeededToSwap);
// @> VULN: redeem is given the leftover pod amount, not the lending-pair shares the swap just minted
_podAmtRemaining = pair.redeem(_podAmtRemaining, address(this), address(this));
```

`_swapPodForBorrowToken` computes `_podAmt - (balanceBefore - balanceAfter)`. After spending 990 of 1000 pods, that is 10.

## Root cause

The swap's return value is documented as remaining pod amount. `redeem` expects share amount. Using one as the other redeems a dust quantity, and assigning `redeem`'s borrow-token return back into `_podAmtRemaining` also destroys the remaining-pod figure the caller thought it still had.

## Preconditions

- The position is self-lending, so the swap target is the lending pair.
- The manager holds 1000 pods and needs 990 borrow tokens. The pair can mint 1 share per pod spent and holds at least 990 borrow tokens.

## Attack walkthrough

1. `removeLeverage` pulls 1000 pods and sets the debt to 990.
2. The swap transfers 990 pods to the dex and mints 990 pair shares to the manager. Pods left on the manager: 10.
3. `redeem` is called with 10. The pair burns 10 shares and sends 10 borrow tokens.
4. 980 shares remain on the manager. The pair still holds 990 borrow tokens.
5. 10 is less than the 990 debt, so the debt is not cleared and nothing is forwarded to the user.
6. The control reads `pair.balanceOf`, redeems 990, and transfers 990 borrow tokens to the user. The manager's share balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["1000 pods must repay 990 borrow tokens"] --> B["Swap spends 990 pods and mints 990 pair shares"]
    B --> C["VULN: redeem is passed the 10 leftover pods"]
    C --> D["10 shares burn and 980 shares stay on the manager"]
    D --> E["Debt stays 990 and the user receives nothing"]
    B --> F["Control redeems the full share balance"]
    F --> G["User receives 990 borrow tokens"]
```

## Impact

The position owner cannot close the leverage. 980 lending-pair shares, backed by 980 borrow tokens, sit on the manager. Only 10 borrow tokens were redeemed, the 990 debt is unchanged, and the owner's borrow-token balance is 0. The control delivers 990 and leaves no shares behind.

## Remediation

After the swap, redeem `IERC20(lendingPair).balanceOf(address(this))` instead of `_podAmtRemaining`, and do not overwrite `_podAmtRemaining` with the borrow tokens `redeem` returns. That is the diff in the Peapods report.

## Fix

**Redeem the lending-pair shares the swap minted, not the leftover pods.** After the
self-lending swap, `_acquireBorrowTokenForRepayment` redeems `pair.balanceOf(address(this))`
and no longer writes `redeem`'s return value into `_podAmtRemaining`, so that variable keeps
meaning the pods that were not spent. That is the only change: storage layout and interface are
as before. This is the fix Peapods shipped in the fixes-review commit
([LeverageManager.sol at 53ac764](https://github.com/peapodsfinance/contracts/blob/53ac7647c3b64fc8a757145de68ee677510009f5/contracts/lvf/LeverageManager.sol#L383-L387)).

```diff
         if (_borrowAmtNeededToSwap > 0) {
             _podAmtRemaining =
                 _swapPodForBorrowToken(address(pod), address(pair), _podAmtReceived, _borrowAmtNeededToSwap);
-            // @> VULN: redeem is given the leftover pod amount, not the lending-pair shares the swap just minted
-            _podAmtRemaining = pair.redeem(_podAmtRemaining, address(this), address(this));
+            // FIX: redeem every lending-pair share the swap minted; _podAmtRemaining keeps the leftover pods
+            pair.redeem(pair.balanceOf(address(this)), address(this), address(this));
         }
     }
```

**Why it stops the exploit.** The harm is the dust redeem: the swap mints 990 shares and only
the 10 leftover pods' worth is redeemed. With the fix `redeem` burns all 990 shares, the manager
receives 990 borrow tokens, the 990 debt is cleared and the position owner receives 990. The
run's check that 980 shares are stuck (`require(stuckShares == 980 ether, "stuck")`) then
reverts with `stuck` and the run is rolled back. Repeating the same deleverage after the revert
leaves 0 shares on the manager, a debt of 0 and 990 borrow tokens with the owner.

**Provenance.** Pashov's C-03 recommendation: redeem
`IERC20(lendingPair).balanceOf(address(this))` and drop the `_podAmtRemaining` assignment.
Peapods' fixes-review commit `53ac764`, listed in the report, does exactly that. The same commit
also converts the swap's target amount with `convertToShares`; that is a separate change which
this PoC's 1:1 lending pair does not need, so the patch adopts only the redeem change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming.sol](patch/src/test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming.sol);
[test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming_patch.sol](test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeem_uses_leftover_pods_and_leaves_debt` (control, original code) | PASS: 980 shares stuck, 10 borrow tokens redeemed, debt 990, owner receives 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stuck`; the same deleverage then leaves 0 shares, debt 0, owner receives 990 |
| `test_patched_deleverageRedeemsMintedShares` (functionality) | PASS: 500 pods / 300 repay pays 300, then 100 pods / 40 repay pays 40; no shares left, debt 0 each time |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the `redeem` call that now burns the
whole share balance.

## How to reproduce

```bash
cd 45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming_exp
forge test
```

`test_exploit_redeem_uses_leftover_pods_and_leaves_debt` asserts 980 shares stuck, 10 borrow tokens received, and a debt of 990. `test_control_redeems_share_balance_and_clears_debt` asserts the user receives 990 and the share balance is 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Peapods-security-review_2024-11-16.md
