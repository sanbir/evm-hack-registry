# BMX — finalize sends WETH before the reward rate is set

> **Vulnerability classes:** vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran_exp.sol](test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the staker is paid **604,800 WETH** immediately and the distributor is left with **0** |
| **Protocol** | BMX Deli Swap `Voter.finalize` |
| **Vulnerable code** | `WETH.transfer` to the distributor runs before `setTokensPerInterval` |
| **Bug class** | Old reward rate is applied to WETH that was just deposited |
| **Finding** | Sherlock (0x73696d616f) — BMX Deli Swap, September 2025 · id 62815, H-8 |
| **Report** | [Judging issue 242](https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging/issues/242) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.md) |
| **Status** | Fixed by notifying the rate before the transfer. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`setTokensPerInterval` calls `updateRewards`, which calls `distribute`. `distribute` pays `tokensPerInterval * time since last distribution`, capped by the distributor's balance.

`finalize` transfers the new WETH **before** that call. The old rate is 1 ether per second and the last distribution is one week old, so pending is **604,800 ether**. That equals the pot just deposited, so `distribute` sends all of it to the staker. The distributor's balance is **0**. Nothing is left to stream over the week.

`run()` does not warp. The block timestamp is already `1_700_000_000`, and the stored `lastDistributionTime` is one week earlier.

## The vulnerable code

```solidity
function finalize() external {
    uint256 toRewards = WETH.balanceOf(address(this));
    WETH.transfer(address(distributor), toRewards); // @> VULN: balance is visible to distribute
    distributor.setTokensPerInterval(toRewards / WEEK);
}
```

`distribute` then does:

```solidity
uint256 amount = pendingRewards();
lastDistributionTime = block.timestamp;
uint256 balance = rewardToken.balanceOf(address(this));
if (amount > balance) amount = balance;
rewardToken.transfer(msg.sender, amount);
```

The fixed order calls `setTokensPerInterval` first. `pending` is still a week of the old rate, but the balance is 0, so the transfer amount is 0. The WETH is moved onto the distributor only after that.

## Root cause

`distribute` pays the previously configured rate out of whatever balance it finds. Depositing the new epoch's WETH before updating the rate makes that balance include the new pot, and a week of the old rate consumes it in one call.

## Preconditions

- `lastDistributionTime` is one week before the block timestamp. No timestamp change happens inside `run()`.
- `tokensPerInterval` is 1 ether per second, so pending is 604,800 ether.
- The distributor holds no WETH until `finalize` transfers the pot.
- One staker receives whatever the tracker is paid.

## Attack walkthrough

1. Mint 604,800 ether of WETH to the voter.
2. Seed the distributor: rate 1 ether per second, last distribution one week ago.
3. `finalize` transfers the pot, then calls `setTokensPerInterval`.
4. `distribute` computes pending of 604,800 ether, sees that balance, and transfers it to the tracker.
5. The tracker pays the staker. The staker holds **604,800 ether**. The distributor holds **0**.

Control: `setTokensPerInterval` runs while the distributor is empty, so the staker is paid **0**. The transfer then leaves **604,800 ether** on the distributor.

## Diagrams

```mermaid
flowchart TD
  A["Old rate is 1 ether per second and a week has elapsed"] --> B["finalize transfers 604800 ether to the distributor"]
  B --> C["setTokensPerInterval calls distribute"]
  C --> D["Pending equals the new balance"]
  D --> E["Distributor sends 604800 ether to the tracker"]
  E --> F["Staker is paid the whole pot and the distributor holds 0"]
```

## Impact

The staker receives **604,800 WETH** in the finalize call, which is the entire weekly pot. The distributor is left with **0**, so later blocks have nothing to stream at the new rate.

## Remediation

Call `setTokensPerInterval` before transferring the WETH. `distribute` then caps the payout at the empty balance, and the deposit remains on the distributor for the week.

## Fix

**Set the new reward rate before transferring the WETH to the distributor.** In `finalize` the
`distributor.setTokensPerInterval` call and the WETH transfer swap places; nothing else changes
(storage layout and interface are the same). This is the fix BMX shipped in
[deli-swap-contracts PR #20](https://github.com/useboardwalk/deli-swap-contracts/pull/20)
("transfer weth to distributor after updating reward interval").

```diff
     function finalize() external {
         uint256 toRewards = WETH.balanceOf(address(this));
-        // @> VULN: WETH is sent before setTokensPerInterval, so distribute spends it at the old rate
-        WETH.transfer(address(distributor), toRewards);
+        // FIX: set the new rate first; distribute settles the old rate against the pre-deposit balance
         distributor.setTokensPerInterval(toRewards / WEEK);
+        WETH.transfer(address(distributor), toRewards);
     }
```

**Why it stops the exploit.** `setTokensPerInterval` still calls `updateRewards` → `distribute`,
which still computes a week of the old rate (604,800 WETH pending). But it now runs while the
new pot is still on the voter, so the payout is capped at the distributor's balance of 0. The
staker is paid **0** at finalize, the **604,800 WETH** lands on the distributor afterwards and
streams at the new rate of 1 WETH per second. The PoC's `run()` checks that the staker got the
whole pot, so on the patched code it reverts with `staker was not paid the whole pot`.

**Provenance.** The Sherlock finding's mitigation ("first call setTokensPerInterval(), then
transfer the WETH") and the protocol's merged fix (PR #20, merge commit `0199def`; the repository
has since moved from `morphex-labs` to `useboardwalk`) are the same reordering. The patch applies
it to the PoC's simplified `Voter`. Old-rate rewards are still paid at finalize, but only from
WETH that was already on the distributor before the new pot arrived.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.sol](patch/src/test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.sol);
[test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran_patch.sol](test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staker_is_paid_the_whole_pot` (control, original code) | PASS: staker paid 604,800 WETH at finalize, distributor left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `staker was not paid the whole pot`; replaying the same steps pays the staker 0 and leaves 604,800 WETH on the distributor, rate 1 WETH/s |
| `test_patched_potStreamsOverTheWeek` (functionality) | PASS: 302,400 WETH after half a week, 604,800 after the full week, distributor drained exactly |
| `test_patched_oldRateSettledFromPreviousBalance` (functionality) | PASS: 60 s at the old rate pays 60 WETH from the previous epoch's 100 WETH; 40 WETH + the new pot stay on the distributor |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Voter`. "Go to the fix" stops on the `setTokensPerInterval` call
that now runs before the WETH moves.

## Sources

- [AuditVault finding 62815](https://github.com/Auditware/AuditVault/blob/main/findings/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.md)
- [Sherlock judging issue 242](https://github.com/sherlock-audit/2025-09-bmx-deli-swap-judging/issues/242)
- Fixed order: [Voter.sol](https://github.com/morphex-labs/deli-swap-contracts/blob/main/src/Voter.sol) calls `setTokensPerInterval` before `WETH.safeTransfer`

### Taxonomy

- `severity/high`
- `vuln/logic/reward-calculation`
