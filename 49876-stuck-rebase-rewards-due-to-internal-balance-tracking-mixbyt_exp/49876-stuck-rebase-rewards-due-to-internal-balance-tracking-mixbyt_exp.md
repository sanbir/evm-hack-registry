# Enjoyoors — rebase rewards sit above userSupply and cannot be withdrawn

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Enjoyoors |
| **Finding** | MixBytes, December 2024, AuditVault 49876 |
| **Vulnerable code** | `_deposit` does `userSupply[token][msg.sender] += amount` |
| **Harm** | A 100 deposit rebases by 25. Withdraw pays 100. The 25 stays in the vault. Share accounting pays 125. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

The vault remembers the token amount it was given, not a share of the tokens it holds. A rebasing token can increase the vault's balance without a deposit. `withdraw` refuses any amount above `userSupply`, so the rebase cannot be paid out.

Deposit 100. Rebase 25 onto the vault. Cash is 125 and `userSupply` is 100. Withdraw of 100 succeeds and 25 remains. There is no later function that pays the residual. Share accounting, `shares * cash / totalShares`, pays 125 and leaves 0.

## The vulnerable code

The audited assignment is `userSupply[token][msg.sender] += amount`.

```solidity
token.transferFrom(msg.sender, address(this), amount);
totalSupply[token_] += amount;
// @> VULN: userSupply[token][msg.sender] += amount ignores later rebases.
userSupply[token_][msg.sender] += amount;
```

The share withdrawal the report recommends:

```solidity
paid = shares * cash / all;
```

## Root cause

`userSupply` is a sum of deposit amounts. The token balance is not that sum once the token rebases. The withdrawal ceiling is the sum, so the extra balance is unowned.

## Preconditions

The listed token rebases, the way stETH or an aToken does. This run uses an explicit `rebase` of 25 on a 100 deposit so the gap does not depend on a second block. No warp.

## Attack walkthrough

1. Deposit 100. `userSupply` becomes 100.
2. Rebase 25 onto the vault. Cash is 125. `userSupply` is still 100.
3. Withdraw 100, the maximum the mapping allows.
4. The depositor received 100. The vault still holds 25.
5. The share payout of the same position is 125.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 100"] --> B["userSupply stores 100"]
    B --> C["Token rebases 25 onto the vault"]
    C --> D["VULN: withdraw ceiling stays 100"]
    D --> E["25 remains in the vault"]
    E --> F["Share accounting pays 125"]
```

## Impact

The depositor cannot withdraw the 25 rebase units. They stay in the vault with no claim path. The share-based withdrawal pays 125 and leaves nothing behind.

## Remediation

Track shares of the vault's token balance, and pay `shares * balance / totalShares` on the way out. Or refuse rebasing tokens and use the wrapped asset.

## Fix

**Track shares of the vault's balance instead of raw deposit amounts.** `userSupply` and
`totalSupply` now count shares: `deposit` mints `amount * totalSupply / cash` shares (1:1 into an
empty vault) and refuses a deposit worth zero shares, and `withdraw` burns the shares `amount` is
worth at the current balance, rounded up. The mappings, their order and the external interface are
unchanged; `withdrawShares` is untouched.

```diff
     function deposit(address token_, uint256 amount) external {
         require(token_ == address(token), "token");
+        uint256 cash = token.balanceOf(address(this));
         token.transferFrom(msg.sender, address(this), amount);
-        totalSupply[token_] += amount;
-        // @> VULN: userSupply[token][msg.sender] += amount ignores later rebases.
-        userSupply[token_][msg.sender] += amount;
+        // FIX: userSupply and totalSupply hold shares of the vault's balance, so a rebase accrues to holders.
+        uint256 shares = totalSupply[token_] == 0 ? amount : amount * totalSupply[token_] / cash;
+        require(shares > 0, "zero shares");
+        totalSupply[token_] += shares;
+        userSupply[token_][msg.sender] += shares;
     }
 
     function withdraw(address token_, uint256 amount) external returns (uint256) {
-        require(userSupply[token_][msg.sender] >= amount, "supply");
-        userSupply[token_][msg.sender] -= amount;
-        totalSupply[token_] -= amount;
+        uint256 all = totalSupply[token_];
+        uint256 cash = token.balanceOf(address(this));
+        // FIX: burn the shares `amount` is worth at the current balance, rounded up in the vault's favour.
+        uint256 shares = (amount * all + cash - 1) / cash;
+        require(userSupply[token_][msg.sender] >= shares, "supply");
+        userSupply[token_][msg.sender] -= shares;
+        totalSupply[token_] = all - shares;
         token.transfer(msg.sender, amount);
         return amount;
     }
```

**Why it stops the exploit.** The harm is the ceiling: on the original code `userSupply` stays at
100 after a rebase of 25, so withdrawing 100 clears the depositor's claim and 25 is left with no
owner. With the fix the deposit is 100 shares, the rebase makes the 125 in the vault worth 1.25 per
share, and withdrawing 100 burns `(100 * 100 + 124) / 125 = 80` shares. The depositor keeps 20
shares, a claim on the 25 still in the vault. The run's last check, that the depositor has no claim
left (`userSupply == 0`), reverts with `supply cleared` and the whole run is rolled back. Replaying
the same steps from a plain depositor, a second `withdraw(25)` empties the vault: 125 paid out, 0 left.

**Provenance.** MixBytes' recommendation 1: track user shares instead of absolute amounts and pay
withdrawals as a share of the total balance. Enjoyoors did not change the code. Their commentary in
the report says the protocol won't support rebasing tokens and a note would be added to the
technical documentation (recommendation 2). The commit the report gives as the status,
[a72a9bf](https://github.com/eq-lab/enjoyoors-evm-contracts/commit/a72a9bf7f514d0947107d60c080971a81fe2c405),
only renames a function in `EnjoyoorsWithdrawalApprover`, and `_deposit` on `main` still adds the raw
amount. The patch applies recommendation 1 to the synthetic `Deposits` in place and adds the
zero-shares guard. Plain share accounting like this still needs a guard against first-depositor
donation inflation (virtual shares or a minimum first deposit) in a production vault; the real
vault's whitelist and `minDeposit` are not part of this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt.sol](patch/src/test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt.sol);
[test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_patch.sol](test/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_patch.sol)
runs the same `Exploit` against it.

```bash
cd 49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_rebase_above_userSupply_stays_in_the_vault` (control, original code) | PASS: got 100, stuck 25, share payout 125 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `supply cleared`; the same steps leave 20 shares after withdrawing 100, then `withdraw(25)` pays the rest: 125 withdrawn, 0 left in the vault |
| `test_patched_rebaseSharedProRata` (functionality) | PASS: Alice deposits 100, rebase 25, Bob deposits 50 for 40 shares; Alice withdraws 125, Bob 50, vault empty; Bob's `withdraw(51)` reverts with `supply` |
| `test_patched_plainDepositWithdraw` (functionality) | PASS: no rebase, shares 1:1; withdraw 40 then `withdrawShares` 60; all 100 back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops in `withdraw`, where 100 tokens now cost 80
shares.

## How to reproduce

```bash
cd 49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49876-stuck-rebase-rewards-due-to-internal-balance-tracking-mixbyt.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Enjoyoors/EVM%20Vaults/README.md#2-stuck-rebase-rewards-due-to-internal-balance-tracking
- Vulnerable source: https://github.com/eq-lab/enjoyoors-evm-contracts/blob/efbc1b269e0f84c631437156a6fa878d51935822/contracts/vault/actions/EnjoyoorsVaultDeposits.sol
