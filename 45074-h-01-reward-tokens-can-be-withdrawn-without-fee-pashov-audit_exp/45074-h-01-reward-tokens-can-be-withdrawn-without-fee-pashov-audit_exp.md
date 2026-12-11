# InterPol: reward tokens leave through withdrawLPToken and skip the fee

> **Vulnerability classes:** `vuln/defi/fee-manipulation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 reward tokens withdrawn. The 10 percent fee, 100 tokens, is not paid |
| **Vulnerable contract** | `HoneyLocker.withdrawLPToken` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Commented-out reward-token check on the LP withdraw path |

## TL;DR

`withdrawERC20` charges `HoneyQueen.computeFees`. With `protocolFees` of 1000, that is 10 percent, rounded up: 1000 tokens cost 100. `withdrawLPToken` is supposed to reject reward tokens. Both checks, `isRewardToken` and `expirations == 0`, are commented out. The owner calls `withdrawLPToken` on a registered reward token and receives all 1000. The beekeeper receives 0. `withdrawERC20` on the same balance pays the owner 900 and the beekeeper 100.

## Background

Pashov Audit Group's InterPol review of 24 December 2024, finding H-01. The locker stakes LP tokens and takes a cut of reward tokens on the way out. The reward-token lines in `withdrawLPToken` were left commented, so that cut can be skipped.

## The vulnerable code

```solidity
function withdrawLPToken(address _LPToken, uint256 _amountOrId) external onlyUnblockedTokens(_LPToken) onlyOwnerOrOperator {
    // if (honeyQueen.isRewardToken(_LPToken)) revert HoneyLocker__HasToBeLPToken();
    // if (expirations[_LPToken] == 0) revert HoneyLocker__HasToBeLPToken();
    if (block.timestamp < expirations[_LPToken]) revert HoneyLocker__NotExpiredYet();
    Token(_LPToken).transferFrom(address(this), recipient(), _amountOrId); // @> VULN
}
```

`computeFees` is solady `mulDivUp(amount, protocolFees, 10000)`. At 1000 bps and 1000 tokens the fee is exactly 100.

The fix is to restore the `isRewardToken` revert so reward tokens must use `withdrawERC20`.

## Root cause

The fee lives on one withdraw function. The other withdraw function transfers the same ERC20 and the guard that would have forced the fee path is commented out.

## Preconditions

- The token is flagged `isRewardToken`. `protocolFees` is 1000.
- The locker holds 1000 of it. `expirations` is 0, the unlocked-locker value, so the remaining timestamp check does not revert.
- The caller is the owner.

## Attack walkthrough

1. The owner confirms `isRewardToken` is true.
2. `withdrawLPToken` evaluates the timestamp check. Expiration 0 does not revert. The commented reward check never runs.
3. The locker approves itself and `transferFrom` sends all 1000 tokens to the owner.
4. The beekeeper's balance is 0.
5. The control calls `withdrawERC20`. The owner receives 900 and the beekeeper receives 100.

## Diagrams

```mermaid
flowchart TD
    A["Reward token is registered and the locker holds 1000"] --> B["Owner calls withdrawLPToken"]
    B --> C["VULN the isRewardToken revert is commented out"]
    C --> D["transferFrom sends the full 1000"]
    D --> E["Beekeeper fee is 0"]
    E --> F["withdrawERC20 would have paid 100 of the 1000"]
```

## Impact

The owner keeps 100 tokens that `withdrawERC20` would have sent to the beekeeper. On this balance that is the entire 10 percent protocol fee. The beekeeper's balance stays 0, and `distributeFees` is never called.

## Fix

**Restore the reward-token checks in withdrawLPToken.** The two commented-out lines at the top
of `withdrawLPToken` become live again: a token that `HoneyQueen` flags as a reward token, or
one that was never deposited as LP (`expirations` is 0), reverts `HoneyLocker__HasToBeLPToken`.
Nothing else changes: no storage layout, interface or `withdrawERC20` change. This is the fix
InterPol shipped ([interpol-contracts commit 81d531b, "H-01: fix"](https://github.com/0xHoneyJar/interpol-contracts/commit/81d531bc90da3f9840449f5a95e7aa6a248f9877)).

```diff
     function withdrawLPToken(address _LPToken, uint256 _amountOrId) external onlyUnblockedTokens(_LPToken) onlyOwnerOrOperator {
-        // if (honeyQueen.isRewardToken(_LPToken)) revert HoneyLocker__HasToBeLPToken();
-        // if (expirations[_LPToken] == 0) revert HoneyLocker__HasToBeLPToken();
+        if (honeyQueen.isRewardToken(_LPToken)) revert HoneyLocker__HasToBeLPToken(); // FIX: reward tokens must leave through withdrawERC20, which takes the fee
+        if (expirations[_LPToken] == 0) revert HoneyLocker__HasToBeLPToken(); // FIX: only tokens deposited as LP (expiration set) leave here
         if (block.timestamp < expirations[_LPToken]) revert HoneyLocker__NotExpiredYet(); // [S2]
         try Token(_LPToken).approve(address(this), _amountOrId) {} catch {} // [S5]
-        Token(_LPToken).transferFrom(address(this), recipient(), _amountOrId); // @> VULN: [S3] reward-token check is commented out, so the full balance leaves with no fee.
-        // FIX: restore `if (honeyQueen.isRewardToken(_LPToken)) revert HoneyLocker__HasToBeLPToken();`
+        Token(_LPToken).transferFrom(address(this), recipient(), _amountOrId); // [S3] only LP tokens reach this transfer now.
+        // FIX: both reward-token checks above are restored, as in the protocol's fix.
     }
```

**Why it stops the exploit.** The attack is a single `withdrawLPToken` call on the reward token.
With the fix, `isRewardToken` returns true and the call reverts `HoneyLocker__HasToBeLPToken`
before the approve and the `transferFrom`. The owner receives 0 reward tokens and the locker keeps
all 1000. The only way out for them is `withdrawERC20`, which still pays the owner 900 and the
beekeeper 100.

**Provenance.** Pashov recommended uncommenting both lines. InterPol's commit does that and, in
the same commit, makes an unlocked LP deposit record expiration `1` instead of `0`, so unlocked LP
tokens still pass the `expirations == 0` check (the audit's caveat about that line). The PoC's
`HoneyLocker` has no deposit function, so only the two restored checks apply here; the patch test
models an unlocked LP deposit by storing expiration `1`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit.sol](patch/src/test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit.sol);
[test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit_patch.sol](test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reward_leaves_with_no_fee` (control, original code) | PASS: owner receives all 1000 reward tokens, beekeeper 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `HoneyLocker__HasToBeLPToken`; locker keeps 1000, owner 0, beekeeper 0 |
| `test_patched_rewardWithdrawERC20PaysFee` (fee path still works) | PASS: `withdrawERC20` pays the owner 900 and the beekeeper 100 |
| `test_patched_lpTokenStillWithdraws` (LP withdrawals still work) | PASS: unlocked LP (expiration 1) withdraws 50 at once; locked LP reverts `NotExpiredYet`, then withdraws 70 after expiry; a never-deposited token must use `withdrawERC20` (4.5 net, 0.5 fee) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `HoneyLocker`. "Go to the fix" stops on the restored
`isRewardToken` check, where the call reverts.

## How to reproduce

```bash
cd 45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit_exp
forge test -vv
```

`test_exploit_reward_leaves_with_no_fee` asserts the owner received 1000 and the beekeeper received 0. `test_control_withdrawERC20_pays_10_percent` asserts a 900 and 100 split. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit.md
- Report: https://github.com/pashov/audits/blob/master/team/md/Interpol-security-review_2024-12-24.md
- HoneyLocker: https://github.com/0xHoneyJar/interpol-contracts/blob/main/src/HoneyLocker.sol
