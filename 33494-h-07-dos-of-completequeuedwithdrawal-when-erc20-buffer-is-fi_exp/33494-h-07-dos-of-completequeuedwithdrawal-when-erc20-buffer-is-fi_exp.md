# Renzo: filling the ERC20 buffer reverts completeQueuedWithdrawal

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/dos/frozen-funds · vuln/dos/lockup

> **Reproduction:** local synthetic. `OperatorDelegator.completeQueuedWithdrawal` and `DepositQueue.onlyRestakeManager` are the audited lines. No fork.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi.md -->
<!-- date: 2024-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Renzo |
| **Finding** | Code4rena H-07, AuditVault 33494 |
| **Vulnerable code** | `DepositQueue.onlyRestakeManager` / `OperatorDelegator.completeQueuedWithdrawal` |
| **Harm** | 100 ezETH stay stuck in EigenLayer. The withdraw queue is paid 0. The control pays 100 ezETH. |
| **Chain** | local synthetic |

## TL;DR

The ERC20 withdrawal buffer target is 100 ezETH and the buffer is empty, so the deficit is 100. `completeQueuedWithdrawal` pulls that 100 out of EigenLayer, approves the deposit queue, and calls `fillERC20withdrawBuffer`. That function still has `onlyRestakeManager`. The caller is the OperatorDelegator, so the call reverts `NotRestakeManager` and the whole completion reverts. The 100 ezETH never leave EigenLayer. Removing the modifier lets the same call finish and pays 100 ezETH into the withdraw queue.

## The vulnerable code

```solidity
/// @dev Allows only the RestakeManager address to call functions
modifier onlyRestakeManager() {
    // @> VULN: OperatorDelegator is not the RestakeManager, so filling the buffer reverts the whole completion
    if (msg.sender != address(restakeManager)) revert NotRestakeManager();
    _;
}

function fillERC20withdrawBuffer(
    address _asset,
    uint256 _amount
) external nonReentrant onlyRestakeManager {
    ...
}
```

`completeQueuedWithdrawal` reaches that modifier whenever the buffer deficit is non-zero:

```solidity
tokens[i].safeApprove(address(restakeManager.depositQueue()), bufferToFill);
restakeManager.depositQueue().fillERC20withdrawBuffer(
    address(tokens[i]),
    bufferToFill
);
```

The recommended change is to drop `onlyRestakeManager`. Anyone who calls the fill is donating ERC20 to the withdraw queue.

## Root cause

The completion path and the buffer-fill path disagree about who is allowed to move tokens into the queue. The delegator is the contract that holds the tokens just withdrawn from EigenLayer. The queue only accepts the RestakeManager. The first time the buffer is short, every ERC20 completion reverts.

## Preconditions

The caller is the native-ETH restake admin. One ERC20 strategy is queued for 100 ezETH. The buffer target is that same 100 ezETH and nothing has been filled yet, so `getBufferDeficit` is 100. The buffer is deliberately small: one withdrawal, no extra tokens, no loop.

## Attack walkthrough

1. EigenLayer's delegation manager holds 100 ezETH for the queued withdrawal. The withdraw queue's buffer target is 100 and its filled amount is 0.
2. The admin records 100 queued shares and calls `completeQueuedWithdrawal`.
3. The delegator reads a deficit of 100, approves the deposit queue, and calls `fillERC20withdrawBuffer`.
4. `onlyRestakeManager` sees `msg.sender` is the OperatorDelegator and reverts.
5. The completion reverts with it. EigenLayer still holds 100 ezETH. The withdraw queue holds 0.

The control deploys a deposit queue without `onlyRestakeManager`. The same 100 ezETH withdrawal completes. The withdraw queue's balance is 100 ezETH and EigenLayer's balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Buffer target is 100 ezETH and the buffer is empty"] --> B["Admin completes a 100 ezETH EigenLayer withdrawal"]
    B --> C["Delegator reads a deficit of 100 and approves the deposit queue"]
    C --> D["VULN: fillERC20withdrawBuffer requires RestakeManager"]
    D --> E["NotRestakeManager reverts the whole completion"]
    E --> F["100 ezETH stay in EigenLayer and the queue is paid 0"]
```

## Impact

Users waiting on the ERC20 buffer cannot be paid from this withdrawal. 100 ezETH that EigenLayer already released back to the delegator are rolled back into the delegation manager and stay there. Repeating the call does not help: the deficit is still 100, so the same revert happens again. The control pays those 100 ezETH into the withdraw queue.

## Remediation

Remove `onlyRestakeManager` from `fillERC20withdrawBuffer`, or allow the OperatorDelegator. Filling the buffer only transfers the caller's ERC20 into the withdraw queue.

## Fix

**Let anyone fill the ERC20 withdraw buffer.** `fillERC20withdrawBuffer` loses its
`onlyRestakeManager` modifier. That is the only change: the modifier definition, the asset check,
the storage layout and the interface stay as they were. This is the fix Renzo shipped for H-07
([PR 87, commit 647bc4c](https://github.com/Renzo-Protocol/Contracts/pull/87/commits/647bc4ca9fa181bf87f1b885e09a887bd0eb6c7c)).

```diff
-    function fillERC20withdrawBuffer(address _asset, uint256 _amount) external virtual onlyRestakeManager {
+    function fillERC20withdrawBuffer(address _asset, uint256 _amount) external virtual { // FIX: no onlyRestakeManager
         require(_asset == address(token), "asset");
         token.transferFrom(msg.sender, address(withdrawQueue), _amount);
         withdrawQueue.creditBuffer(_amount);
```

**Why it stops the exploit.** The DoS needs the fill call from OperatorDelegator to revert. With
the fix the call is accepted: the deposit queue pulls the 100 ezETH the delegator just approved
and sends them to the withdraw queue, and `bufferFilled` goes from 0 to 100. The completion returns
normally, so EigenLayer holds 0 and the withdraw queue holds 100 ezETH. The PoC's `run()` requires
the completion to have reverted, so on the patched code it reverts with `completion did not revert`
and is rolled back. Sending the same completion again as the same admin pays the queue 100 ezETH.
Opening the function to everyone is safe because it only moves the caller's own approved ezETH
into the withdraw queue: a caller cannot pull tokens it was not approved for.

**Provenance.** Renzo's mitigation repository lists commit 647bc4c of PR 87 as the H-07 fix, and
the mitigation review confirmed it; [0xCiphky's review](https://github.com/code-423n4/2024-06-renzo-mitigation-findings/issues/11)
quotes the fixed `fillERC20withdrawBuffer` without the modifier. The PR's repository is not
public, so the patch follows that quote. It matches the warden's recommended mitigation. The real
function also keeps its `nonReentrant` guard; the PoC's simplified deposit queue never had one.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi.sol](patch/src/test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi.sol);
[test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi_patch.sol](test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_buffer_fill_reverts_and_sticks_N` (control, original code) | PASS: completion reverts, 100 ezETH stuck in EigenLayer, queue paid 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `completion did not revert`; the same completion pays the queue 100 ezETH, 0 left in EigenLayer |
| `test_patched_completionFillsDeficitAndRedepositsRest` (functionality) | PASS: a 100 ezETH withdrawal with a 30 deficit fills 30 and re-deposits 70; with a full buffer everything is re-deposited |
| `test_patched_openFillOnlyMovesCallersTokens` (functionality) | PASS: a donor's 10 ezETH fill reaches the queue; filling beyond its allowance reverts; a wrong asset reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed deposit queue. "Go to the fix" stops on the transfer that now moves the
100 ezETH into the withdraw queue.

## How to reproduce

```bash
cd 33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi_exp
forge test -vv
```

`run()` does not warp. The forge log shows `stuck ezETH: 100000000000000000000` and `queue paid: 0`. The control log shows `control paid: 100000000000000000000`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi.md
- Code4rena report: https://code4rena.com/reports/2024-04-renzo
- Reviewed tree: https://github.com/code-423n4/2024-04-renzo/blob/main/contracts/Delegation/OperatorDelegator.sol
- Deposit queue: https://github.com/code-423n4/2024-04-renzo/blob/main/contracts/Deposits/DepositQueue.sol
