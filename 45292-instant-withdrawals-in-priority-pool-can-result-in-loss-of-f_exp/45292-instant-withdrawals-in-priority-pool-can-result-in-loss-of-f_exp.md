# Stake.Link — instant withdrawals can burn LST while stranding underlying

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

> **Reproduction:** Fully local, cheatcode-free synthetic. Run `forge test -vvv` in this folder.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Stake.Link StakingProxy |
| Finding | AuditVault 45292 |
| Impact | High |
| Reproduction | Local synthetic; no mainnet fork |
| Vulnerable contract | `PriorityPool` |
| Compiler | Solidity 0.8.24 |

## TL;DR

During an instant withdrawal, PriorityPool receives underlying assets from StakingPool and reduces `toWithdraw`, but it never increments `withdrawn`. StakingProxy has already burned the user LST, while the final transfer is skipped and the underlying remains trapped in PriorityPool.

## Vulnerable code

The minimized contract preserves the reported operation with an `@> VULN` marker in [the synthetic](test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol).

## Root cause

The instant-withdraw branch executes `stakingPool.withdraw` and then only subtracts `fromPool` from `toWithdraw`. It omits `withdrawn += fromPool`, so the subsequent payout condition is false even after liquidity has reached PriorityPool.

## Preconditions

Instant withdrawals are enabled and StakingPool has enough underlying liquidity for the requested redemption.

## Attack walkthrough

The synthetic starts with 500 underlying tokens in StakingPool and 500 LST in StakingProxy. After instant withdrawal, the proxy LST balance is zero, the proxy receives zero underlying, and PriorityPool holds all 500 withdrawn tokens.

## Diagrams

```mermaid
flowchart TD
    A["StakingProxy owns 500 LST"] --> B["Proxy burns 500 LST"]
    B --> C["PriorityPool pulls 500 underlying"]
    C --> D["VULN: withdrawn remains zero"]
    D --> E["PriorityPool retains 500 tokens"]
```

## Impact

A legitimate StakingProxy redemption can permanently destroy the holder LST claim without delivering the corresponding underlying asset. The proof asserts all three post-conditions on chain.

## Remediation

After an instant withdrawal succeeds, add `withdrawn += toWithdrawFromPool` before the final transfer. Keep a regression test that checks both LST burn and underlying receipt.

## Fix

**Derive withdrawn from what was actually taken out, after both withdrawal branches.**
`PriorityPool._withdraw` no longer declares `withdrawn` up front and sets it only in the queue
branch. After the queue and instant-withdraw branches it computes `withdrawn = _amount - toWithdraw`,
so whatever either branch supplied is paid out. Nothing else changes: the storage layout, the
interface and the other contracts are as before. This is the fix Stake.Link shipped
([commit 5f3d282](https://github.com/stakedotlink/contracts/commit/5f3d2829f86bc74d6b9e805d7e61d9392d6b21b1)).

```diff
-function _withdraw(address _account,uint _amount,bool,bool,bytes[] memory _data) internal returns(uint){uint toWithdraw=_amount;uint withdrawn;if(totalQueued!=0){uint q=toWithdraw<=totalQueued?toWithdraw:totalQueued;totalQueued-=q;toWithdraw-=q;withdrawn=q;}if(toWithdraw!=0&&allowInstantWithdrawals){uint fromPool=stakingPool.canWithdraw()<toWithdraw?stakingPool.canWithdraw():toWithdraw;if(fromPool!=0){stakingPool.withdraw(address(this),address(this),fromPool,_data);toWithdraw-=fromPool; // @> VULN: withdrawn is not increased after instant withdrawal.
-// FIX: withdrawn += fromPool; before the final transfer.
-}}if(withdrawn!=0) token.transfer(_account,withdrawn);return withdrawn;}}
+function _withdraw(address _account,uint _amount,bool,bool,bytes[] memory _data) internal returns(uint){uint toWithdraw=_amount;if(totalQueued!=0){uint q=toWithdraw<=totalQueued?toWithdraw:totalQueued;totalQueued-=q;toWithdraw-=q;}if(toWithdraw!=0&&allowInstantWithdrawals){uint fromPool=stakingPool.canWithdraw()<toWithdraw?stakingPool.canWithdraw():toWithdraw;if(fromPool!=0){stakingPool.withdraw(address(this),address(this),fromPool,_data);toWithdraw-=fromPool; // FIX: withdrawn is no longer tracked per branch; it is derived below.
+// FIX: withdrawn = _amount - toWithdraw counts the queued and the instant part alike (Stake.Link 5f3d282).
+}}uint withdrawn=_amount-toWithdraw;if(withdrawn!=0) token.transfer(_account,withdrawn);return withdrawn;}}
```

**Why it stops the exploit.** The harm is the skipped payout: StakingProxy burns its 500 LST, the
instant branch pulls 500 tokens from StakingPool into PriorityPool, but `withdrawn` stays 0 and the
tokens never leave PriorityPool. With the fix, `withdrawn = 500 - 0 = 500` and PriorityPool transfers
the 500 tokens to the proxy. The run's check that the proxy was not paid
(`require(token.balanceOf(address(proxy))==0)`) reverts with `proxy unexpectedly paid`, the run is
rolled back, and the proxy keeps its 500 LST. Repeating the same withdrawal outside the run, the
proxy burns 500 LST and receives 500 tokens; PriorityPool keeps 0.

**Provenance.** Cyfrin recommended updating `withdrawn` in the instant-withdraw branch. Stake.Link
instead removed the per-branch bookkeeping and derives `withdrawn` from `_amount - toWithdraw` after
both branches ([commit 5f3d282](https://github.com/stakedotlink/contracts/commit/5f3d2829f86bc74d6b9e805d7e61d9392d6b21b1),
verified by Cyfrin). The patch applies that change to the PoC's reduced `PriorityPool`. In the real
contract the payout happens in the caller using the returned value; here the transfer sits at the end
of `_withdraw`, so `withdrawn` is computed just before it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol](patch/src/test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol);
[test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f_patch.sol](test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: proxy LST 500 → 0, proxy receives 0 tokens, 500 tokens stuck in PriorityPool |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `proxy unexpectedly paid`; proxy keeps 500 LST, 0 tokens in PriorityPool; the same withdrawal outside the run pays the proxy 500 |
| `test_patched_queuedAndInstantWithdrawalsPayOut` (functionality) | PASS: queue-only withdrawal of 150 pays 150; mixed withdrawal of 300 (50 queued + 250 instant) pays 300; with instant withdrawals off and no queue nothing is paid |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed PriorityPool. "Go to the fix" stops on the line that derives `withdrawn`
and transfers the 500 tokens to the proxy.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f_exp
forge test -vvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.md)
- [Cyfrin assessment](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-01-20-cyfrin-stakedotlink-stakingproxy-v2.0.md)
- Reduced local source: [test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol](test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol)
