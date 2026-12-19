# SushiXSwap — zero withdraw reads the wallet, not BentoBox

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | SushiXSwap |
| **Finding** | Sigma Prime sushi-swap-stable-pool, AuditVault 19616 |
| **Vulnerable code** | `ACTION_DST_WITHDRAW_FROM_BENTOBOX` inside `cook` |
| **Harm** | 1000 bridged shares stay in BentoBox under SushiXSwap. The intended user receives 0. Anyone withdraws the 1000. |
| **Chain** | local synthetic |

## TL;DR

When `amount` is 0, the destination withdraw-from-BentoBox action sets `amount` to `IERC20(token).balanceOf(address(this))`. That is the swap contract's wallet, not its BentoBox shares. If `shares` is also 0, the withdraw pays nothing. The shares remain owned by SushiXSwap, and a later cook that passes the real amount takes them. `sgReceive` does not stop this: the original payload succeeds.

## The vulnerable code

The assignment is the one the deposit action still uses, applied to the withdraw action the review names:

```solidity
if (amount == 0) {
    // @> VULN: wallet balance, not bento.balanceOf(token, address(this))
    amount = Asset(token).balanceOf(address(this));
}
bento.withdraw(token, address(this), to, amount, shares);
```

The fix, which the current `ACTION_DST_WITHDRAW_OR_TRANSFER_FROM_BENTOBOX` uses, is: if both `amount` and `shares` are 0, set `shares = bento.balanceOf(token, address(this))`.

## Root cause

The zero shortcut was copied from the path that sweeps tokens the contract already holds. This action sweeps a BentoBox position. The wallet balance is the wrong number, and it is 0 in the case the shortcut exists for.

## Preconditions

A bridge payload deposits shares into BentoBox for SushiXSwap and then cooks a withdraw with `amount = 0` and `shares = 0`. The contract's ERC20 wallet balance for that token is 0. `cook` does not check `msg.sender`.

## Attack walkthrough

1. Credit 1000 shares to SushiXSwap in BentoBox.
2. Cook the zero shortcut to the intended user. `amount` becomes 0. The user receives 0. The 1000 shares are still there.
3. Cook the same action with `amount = 1000` and `to = attacker`. The `amount == 0` branch does not run.
4. The attacker holds 1000. The box balance is 0.

The control, on the same zero cook, loads the BentoBox balance into `shares`. The user receives 1000. A follow-up withdraw of 1000 reverts.

## Diagrams

```mermaid
flowchart TD
    A["1000 shares sit in BentoBox under SushiXSwap"] --> B["Cook amount 0 and shares 0"]
    B --> C["VULN: amount is set to the wallet balance"]
    C --> D["Wallet balance is 0 so the user is paid 0"]
    D --> E["Shares stay owned by SushiXSwap"]
    E --> F["Anyone cooks amount 1000 to themselves"]
    F --> G["Attacker holds 1000 and the box is empty"]
```

## Impact

Tokens left in BentoBox under SushiXSwap are not delivered to the bridge recipient. Any later caller withdraws them. Here that is 1000 tokens.

## Remediation

When both `amount` and `shares` are 0, set `shares` from `bentoBox.balanceOf(token, address(this))` before withdrawing.

## Fix

**Set shares from the BentoBox balance when amount and shares are both zero.** `cook` enters the zero shortcut only when `amount` and `shares` are both 0, and then sets `shares` from `bento.balanceOf(token, address(this))`. The wallet balance is not read. Storage layout and the `cook` arguments are unchanged, and `cook` stays callable by anyone.

```diff
             (address token, address to, uint256 amount, uint256 shares) =
                 abi.decode(data, (address, address, uint256, uint256));
-            if (amount == 0) {
-                // @> VULN: wallet balance, not bento.balanceOf(token, address(this))
-                amount = Asset(token).balanceOf(address(this));
+            if (amount == 0 && shares == 0) {
+                // FIX: BentoBox shares, not the wallet balance
+                shares = bento.balanceOf(token, address(this));
             }
             lastAmount = amount;
             lastShares = shares;
```

**Why it stops the exploit.** The run credits 1000 shares to SushiXSwap, then cooks `amount = 0` and `shares = 0`. The patched cook sets `shares` to 1000 and `bento.withdraw` pays the recipient. `require(token.balanceOf(victim) == 0, "user got nothing")` then reverts, so the steal cook never runs. The revert rolls the call back and the attacker holds 0. Running those two cooks without that check pays the recipient 1000, and a later withdraw of 1000 reverts with `box`.

**Provenance.** This is the assignment Sushi ships in `ACTION_DST_WITHDRAW_OR_TRANSFER_FROM_BENTOBOX` ([SushiXSwap.sol at b759f9b](https://github.com/sushiswap/sushixswap/blob/b759f9b5936b835e9a47bd834dfc5850e9482140/contracts/SushiXSwap.sol)): if both values are 0, `share = bentoBox.balanceOf(token, address(this))`, then `_transferFromBentoBox`. Sigma Prime recommended that same assignment ([review](https://github.com/sigp/public-audits/blob/master/reports/sushi/sushi-swap-stable-pool/review.pdf)). This model has no `unwrapBento` flag and withdraws in one call, so the patch is only that assignment. It does not restrict callers.

**Verified with Foundry.** The patched copy is
[patch/src/test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush.sol](patch/src/test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush.sol);
[test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush_patch.sol](test/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_shortcut_leaves_shares_for_anyone` (control, original code) | PASS: attacker receives 1000, recipient stays at 0, box ends at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `user got nothing`; replaying the cooks pays the recipient 1000 and the attacker's withdraw of 1000 reverts with `box` |
| `test_patched_zeroShortcutPaysBentoBalance` (functionality) | PASS: zero cook pays the 1000 box shares while 7 wallet tokens stay put; 400 by amount and 250 by shares pay exactly that, and a final zero cook pays the remaining 350 (user 2000, wallet still 7) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed cook. "Go to the fix" stops on the line that sets `shares` from `bento.balanceOf`.

## How to reproduce

```bash
cd 19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19616-wrong-balance-checked-before-withdrawal-sigmaprime-none-sush.md
- Sigma Prime review: https://github.com/sigp/public-audits/blob/master/reports/sushi/sushi-swap-stable-pool/review.pdf
- Current cook, with the withdraw branch fixed: https://github.com/sushiswap/sushixswap/blob/master/contracts/SushiXSwap.sol
