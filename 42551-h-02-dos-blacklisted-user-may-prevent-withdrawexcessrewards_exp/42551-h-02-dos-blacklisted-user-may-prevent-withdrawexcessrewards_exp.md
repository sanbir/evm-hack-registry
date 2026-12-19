# FactoryDAO — Blacklisted user may permanently block `withdrawExcessRewards`

> **Vulnerability classes:** impact/frozen-funds · impact/dos · genome/reward-accounting · dos-resistance

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_exp.sol](test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.md -->
<!-- date: 2022-05 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/token` · genome: `frozen-funds` · `locked-funds` · `dos-resistance` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — one non-receivable depositor (e.g. blacklisted) can never `withdraw()`, so `totalDepositsWei` never hits 0 and **owner excess rewards lock forever** |
| **Protocol** | [FactoryDAO](https://code4rena.com/reports/2022-05-factorydao) — `PermissionlessBasicPoolFactory` |
| **Vulnerable code** | `withdraw` transfer loop + `withdrawExcessRewards` `totalDepositsWei == 0` gate |
| **Bug class** | Push-payment DoS coupled to global excess-reward gate |
| **Finding** | Code4rena — FactoryDAO, 2022-05 · #42551 (H-02) · reporter **IllIllI** / AuditsAreUS |
| **Report** | [2022-05-factorydao](https://code4rena.com/reports/2022-05-factorydao) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.md) |
| **Status** | Audit finding — confirmed and fixed. Local synthetic reproduces the lock. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `withdraw` AND-chains every ERC20 transfer and reverts if any fails.
2. A blacklisted (or paused-token) user can never clear their deposit.
3. `withdrawExcessRewards` requires `totalDepositsWei == 0`.
4. HARM in the PoC: attacker deposits **1 wei**, gets blacklisted; after honest users leave, owner excess rewards remain locked in the factory.

---

## The vulnerable code

From `code-423n4/2022-05-factorydao@db41580` `PermissionlessBasicPoolFactory.sol`:

```solidity
for (uint i = 0; i < rewards.length; i++) {
    ...
    success = success && IERC20(pool.rewardTokens[i]).transfer(receipt.owner, transferAmount); // @> VULN
}
success = success && IERC20(pool.depositToken).transfer(receipt.owner, receipt.amountDepositedWei);
require(success, 'Token transfer failed');

// withdrawExcessRewards:
require(pool.totalDepositsWei == 0, 'Cannot withdraw until all deposits are withdrawn'); // @> VULN
```

**Fix:** allow excess withdrawal after pool end / timeout, or use try/catch + pull payments so one bad recipient cannot brick the pool.

---

## Root cause

A local per-user transfer failure is coupled to a **global** owner withdrawal precondition. The cost to an attacker is negligible (1 wei deposit + becoming non-receivable).

---

## Preconditions

- Pool with deposit + reward tokens that can blacklist or fail transfers.
- Attacker can deposit a tiny amount and become non-receivable on at least one transferred token.

---

## Attack walkthrough

1. Honest user deposits 50e18; attacker deposits 1 wei; rewards funded.
2. Attacker is blacklisted on the reward token.
3. Honest withdraw succeeds; attacker withdraw reverts on failed transfer.
4. `totalDepositsWei == 1` forever → `withdrawExcessRewards` reverts → excess rewards stuck.

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker deposits 1 wei"] --> B["Attacker blacklisted on reward token"]
    B --> C["Honest users withdraw"]
    C --> D["Attacker withdraw reverts on transfer"]
    D --> E["totalDepositsWei never 0"]
    E --> F["withdrawExcessRewards reverts forever"]
    F --> G["HARM: owner excess rewards locked"]
```

```mermaid
sequenceDiagram
    participant H as Honest
    participant A as Attacker
    participant F as PoolFactory
    participant R as RewardToken
    H->>F: deposit 50e18
    A->>F: deposit 1 wei
    A->>R: setBlacklist attacker
    H->>F: withdraw OK
    A->>F: withdraw
    F->>R: transfer attacker rewards
    R-->>F: false
    F-->>A: revert Token transfer failed
    Note over F: totalDepositsWei still 1
    F-->>F: withdrawExcessRewards reverts
```

## Remediation

```diff
- require(pool.totalDepositsWei == 0, 'Cannot withdraw until all deposits are withdrawn');
+ // allow after pool end timestamp, or skip failed recipients via try/catch pull pattern
```

## Fix

**Credit a failed withdraw payout instead of reverting the cash-out.** `withdraw` now closes the receipt and decrements `totalDepositsWei` before paying out. A reward or deposit transfer that returns false or reverts is stored in `claimable` instead of reverting the whole call. The `totalDepositsWei == 0` gate on `withdrawExcessRewards` is unchanged; existing selectors stay, and `claimable` is appended after `taxes`.

```diff
         uint256[] memory rewards = _pendingRewards(receiptId);
-        bool success = true;
+
+        // Close the receipt before payouts so a failed transfer cannot keep the deposit counted.
+        pool.totalDepositsWei -= receipt.amountDepositedWei;
+        receipt.withdrawn = true;
 
         for (uint256 i = 0; i < rewards.length; i++) {
             pool.rewardsWeiClaimed[i] += rewards[i];
             pool.rewardFunding[i] -= rewards[i];
             uint256 tax = (pool.taxPerCapita * rewards[i]) / 1000;
             uint256 transferAmount = rewards[i] - tax;
             taxes[receipt.poolId][i] += tax;
-            success = success && MockERC20(pool.rewardTokens[i]).transfer(receipt.owner, transferAmount); // @> VULN: failed transfer (blacklist) bricks whole withdraw
+            _payOrCredit(pool.rewardTokens[i], receipt.owner, transferAmount); // FIX: failed payout is credited
         }
 
-        success = success && MockERC20(pool.depositToken).transfer(receipt.owner, receipt.amountDepositedWei);
-        require(success, "Token transfer failed");
-
-        pool.totalDepositsWei -= receipt.amountDepositedWei;
-        receipt.withdrawn = true;
+        _payOrCredit(pool.depositToken, receipt.owner, receipt.amountDepositedWei);
+    }
+
+    /// @dev Push the tokens if the recipient can receive them; otherwise credit a later claim.
+    function _payOrCredit(address token, address to, uint256 amount) internal {
+        if (amount == 0) return;
+        bool ok;
+        try MockERC20(token).transfer(to, amount) returns (bool success) {
+            ok = success;
+        } catch {
+            ok = false;
+        }
+        if (!ok) claimable[to][token] += amount;
+    }
+
+    function claim(address token) external {
+        uint256 amount = claimable[msg.sender][token];
+        require(amount > 0, "nothing to claim");
+        claimable[msg.sender][token] = 0;
+        require(MockERC20(token).transfer(msg.sender, amount), "Token transfer failed");
     }
```

**Why it stops the exploit.** After the honest user withdraws, the blacklisted attacker still calls `withdraw`. The reward transfer returns false. On the original factory that reverted the cash-out and left `totalDepositsWei` at 1, so `withdrawExcessRewards` stayed closed. With the patch the 2 wei of unpaid rewards are credited, the 1 wei deposit is returned, and `totalDepositsWei` is 0. The exploit's `require(!attackerOk, "attacker withdraw must fail")` then reverts, and a replay of the same steps lets the owner call `withdrawExcessRewards`.

**Provenance.** Code4rena recommended allowing `withdrawExcessRewards` after a timeout. FactoryDAO's [PR 2](https://github.com/code-423n4/2022-05-factorydao/pull/2) (cited on [issue 57](https://github.com/code-423n4/2022-05-factorydao-findings/issues/57) as the resolution) added `withdrawEmergency` and kept the empty-pool gate; `withdraw` still reverted when a transfer paid 0. That PR was never merged, the new function is never called by this PoC's `run()`, and a depositor who simply does not exit still leaves `totalDepositsWei` above 0. The sponsor's first comment was to wrap transfers in try/catch. This PoC's token returns false on blacklist rather than reverting, so the patch checks the return value and credits a pull claim.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.sol](patch/src/test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.sol); [test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_patch.sol](test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_blacklisted_user_blocks_excess_rewards` (control, original code) | PASS: attacker withdraw reverts, `totalDepositsWei` stays 1, excess rewards stay in the factory |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker withdraw must fail`; replay closes the 1 wei receipt, credits 2 reward wei, and `withdrawExcessRewards` succeeds |
| `test_patched_honestWithdrawAndClaimStillWork` (honest flow) | PASS: honest user receives 99999999999999999998 reward wei and 50e18 deposit; after unblacklist, `claim` pays the 2 credited wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed factory. "Go to the fix" stops on the credit of the attacker's failed reward payout.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_exp
forge test -vvv
```

## Sources

- AuditVault finding: [42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.md](https://github.com/Auditware/AuditVault/blob/main/findings/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.md)
- Code4rena report: [2022-05-factorydao](https://code4rena.com/reports/2022-05-factorydao)
- Vulnerable repo: [code-423n4/2022-05-factorydao@db41580](https://github.com/code-423n4/2022-05-factorydao/blob/db415804c06143d8af6880bc4cda7222e5463c0e/contracts/PermissionlessBasicPoolFactory.sol)
