# LULA: pre-accumulated reward redeemed against a manipulable pool

<!-- source-defihacklabs: https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209 (LULA_exp.sol) -->
<!-- defihacklabs-sol: https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LULA_exp.sol -->

> **Vulnerability classes:** vuln/logic · vuln/access-control

> **Reproduction:** a self-contained, faithful reconstruction of the incident's core
> bug — local deploy, **no fork** — both gates green (registry `forge test` PASS +
> browser Playground `VERDICT: PASS`). Basis: [DeFiHackLabs PR #1209](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209)
> ([`LULA_exp.sol`](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LULA_exp.sol), the upstream fork replay).

---

## Key info

| | |
|---|---|
| **Loss** | ~578,295 USDT |
| **Chain** | BNB Chain |
| **Vulnerable contract** | `0xbd4fd5a3…` (Finding #2026: LulaReward) |
| **Bug class** | Finding #2026: LulaReward |

---

## Root cause

LULA's reward payout redeems a pre-accumulated referral/team reward credit by SELLING the credited LULA into the LULA/USDT pair for USDT at the live spot, with no cap and no TWAP. Weeks earlier the attacker accumulated a large reward credit for free; redeeming it against the pool pays out far more USDT than was ever deposited, draining the pair (~578,295 USDT). In the live tx the attacker also flash-loaned USDT to sweep LULA out of the pair first, maximising the pool deflation and the payout. Every step is a public function driven by attacker-controlled on-chain state - no owner key, no privileged signer.

```solidity
    // @> VULN: redeems the (free, pre-accumulated) reward by dumping the credited
```

## Why it's exploitable here

LULA's reward payout redeems a pre-accumulated referral/team reward credit by SELLING the credited LULA into the LULA/USDT pair for USDT at the live spot, with no cap and no TWAP. Weeks earlier the attacker accumulated a large reward credit for free; redeeming it against the pool pays out far more USDT than was ever deposited, draining the pair (~578,295 USDT). In the live tx the attacker also flash-loaned USDT to sweep LULA out of the pair first, maximising the pool deflation and the payout. Every step is a public function driven by attacker-controlled on-chain state - no owner key, no privileged signer.

## Attack path

```mermaid
flowchart TD
  S0["Unbacked reward, no cap"]
  S1["Redeem the pre-accumulated reward"]
  S2["Setup: the pair LULA reserve"]
  S3["Setup: the pair USDT reserve"]
  S4["Setup: the pre-accumulated reward"]
  H["LULA's reward payout redeems a pre-accumulated referral/"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **L74** — Unbacked reward, no cap: The reward vault redeems a pre-accumulated credit by dumping the credited LULA into the pair - no cap, no TWAP.
2. **L75** — Redeem the pre-accumulated reward: Root cause: claimReward sells the free, pre-accumulated reward LULA into the LULA/USDT pair at the live spot, so an oversized unbacked credit drains the pair's USDT.
3. **L87** — Setup: the pair LULA reserve: Setup: the LULA/USDT pair's pre-attack reserves the reward redemption drains.
4. **L88** — Setup: the pair USDT reserve: Setup: ~600K USDT backs the pair - the asset the attacker walks away with.
5. **L89** — Setup: the pre-accumulated reward: Setup: ~12 days of prior referral/team accrual credited to the attacker for free.

## Fix

**Pay rewards from the reward contract's own LULA instead of redeeming them against the pair.**
`claimReward()` now pays the credited LULA out of the reward contract's own balance and first
requires that balance to cover the credit. It no longer calls the pair, so a claim cannot move
the pool's reserves or take its USDT. Storage layout and function names are unchanged; the only
interface change is that `claimReward()` now returns the LULA paid instead of the USDT received.

```diff
-    // @> VULN: redeems the (free, pre-accumulated) reward by dumping the credited
-    // LULA into the pair for USDT at the manipulable live spot — no cap, no TWAP —
-    // so an oversized unbacked credit drains the pair's USDT reserve.
-    function claimReward() external returns (uint256 usdtOut) {
+    // FIX: the reward is paid in LULA out of this contract's own balance. It is
+    // never redeemed against the LULA/USDT pair, so a claim cannot move the pool's
+    // reserves or take its USDT, however large the accrued credit is.
+    function claimReward() external returns (uint256 paid) {
         uint256 amount = rewardLula[msg.sender];
         rewardLula[msg.sender] = 0;
-        usdtOut = pair.swapLulaForUsdt(amount, msg.sender); // @> VULN: unbacked reward LULA sold into the pool with no cap/TWAP
+        require(lula.balanceOf(address(this)) >= amount, "reward not backed"); // FIX: only LULA the vault actually holds
+        paid = amount;
+        lula.transfer(msg.sender, amount); // FIX: pay the reward directly; no swap against the pair
     }
```

**Why it stops the exploit.** The attack cashes in a 22,000,000 LULA reward credit that nothing
backs. On the original code the claim sells that credit into the pair and pays the attacker
584,031.94 USDT out of the pair's 600,000. On the patched code the claim pays from the reward
contract's own LULA, which is 0, so it reverts with `reward not backed`. The revert also restores
the credit. The pair keeps all 600,000 USDT, its reserves do not move, and the attacker gets
nothing.

**Provenance.** We found no code fix from LULA. [BlockSec's analysis](https://blocksec.com/blog/web3-security-coldcard-entropy-lula-exploits)
names the cause in the real contracts. The reward-claim path (`Rental.claimTeamReward()`, reached
through EIP-7702-delegated wallets that pass its EOA-only check) calls the LULA token's
`recycle()`. That call moves LULA directly out of the PancakeSwap pair, and `sync()` then writes
the drained balance into the reserves. BlockSec's guidance is that no token path should be able
to move an AMM pair's balances. This PoC models the reward path more simply, as a claim that is
redeemed against the pair. The code fix is ours and applies BlockSec's guidance to that model:
rewards are paid only from funded LULA and never touch the pair.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/2026-07-LULA.sol](patch/src/test/2026-07-LULA.sol);
[test/2026-07-LULA_patch.sol](test/2026-07-LULA_patch.sol) runs the same `Exploit` against it.

```bash
cd 2026-07-LULA_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rewardRecycle_drainsPair` (control, original code) | PASS: 584,031.94 USDT drained from the pair to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `reward not backed`; the pair keeps 600,000 USDT and both reserves, and the attacker gets 0 USDT |
| `test_patched_backedRewardPaidWithoutTouchingPair` (rewards still pay) | PASS: a funded 400 LULA reward is paid in LULA, the credit is cleared, a second claim pays 0, and the pair is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed reward contract. "Go to the fix" stops on the balance check in
`claimReward()` that now reverts.

## PoC

Registry (Foundry, local deploy — faithful reconstruction + harm-asserting test):

```bash
cd 2026-07-LULA_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the
harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc`
**VERDICT: PASS**).

## Sources

- **Basis / upstream PoC:** [DeFiHackLabs PR #1209 — LULA_exp.sol](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LULA_exp.sol) (fork replay of the on-chain tx).
- DeFiHackLabs incident collection: [SunWeb3Sec/DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs).
