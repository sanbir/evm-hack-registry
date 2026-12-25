# BitCat — a reward reserve is paid to current LP holders by live balance, forced out by free zero-amount transfers

> **Vulnerability classes:** vuln/logic/reward-by-live-balance · vuln/access-control/unprotected-function · vuln/defi/reward-pool-drain
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 137,238,804 and `[PASS] testExploit` plus `[PASS] testControl_NoRewardLoopNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~4.3K USD.** The attacker took **854.76M of the 925.34M BitCat/USDT LP** the token held for rewards (2,600.80 USDT in, 6,942.42 USDT out across 107 transactions in seven minutes). The offline PoC (5,000 of the attack's 15,000 trigger transfers) nets **3,985.806036961827371159 USDT** and drains the pair from 15,466.89 to 11,275.61 USDT. |
| **Vulnerable contract** | BitCat token [`0xf01a088dC56006fc7b2bB084092EB7e4b9734Ca7`](https://bscscan.com/address/0xf01a088dc56006fc7b2bb084092eb7e4b9734ca7#code) |
| **Victim** | the reward LP BitCat keeps: 798.94M in the token contract and 126.40M in the highFeePool [`0x39dF4Bcd78C2Fc4456F31690Ac13359dE3657dC3`](https://bscscan.com/address/0x39df4bcd78c2fc4456f31690ac13359de3657dc3); the USDT leaves the BitCat/USDT pair [`0x6116Cb1afb1231C90b722bD2C63e9e99dC3b66e0`](https://bscscan.com/address/0x6116cb1afb1231c90b722bd2c63e9e99dc3b66e0) |
| **Attack tx** | [`0x7e1c8044791250ebb0afe0834f6974d27cfae61199505ba6a764b05b23424e90`](https://bscscan.com/tx/0x7e1c8044791250ebb0afe0834f6974d27cfae61199505ba6a764b05b23424e90) (cash-out) |
| **Chain / block / date** | BNB Chain / fork block **137,238,804** (one block before the attacker's first buy) / 2026-12-03 |

## TL;DR

BitCat builds LP from its own trading fees and keeps it: five sixths in the token contract, one sixth in a `highFeePool`. Every transfer to or from its PancakeSwap USDT pair runs `_splitOtherToken2Ldx()`, which hands 60% of the token contract's LP balance to the next ten addresses in the `ldxUser` list, each getting a slice of that pot proportional to the LP it holds **right now**:

```solidity
rewardAmount = pair.balanceOf(user).mul(thisAmount).div(tokenTotal);
```

There is no holding period, no record of what an address has already been paid, and the trigger is free: a transfer of **0** BitCat to the pair still runs the whole distribution, and the LP it pays out raises the paid address's balance for the next round. An attacker that makes itself the largest listed LP holder is paid a growing slice every time its turn comes up, and it can force that turn as many times as gas allows.

Two further open doors complete the drain. `rescueToken(token, amount)` is permissionless for anyone who sends 0.1 BNB and moves **all** of the highFeePool's LP (the NFT holders' reward reserve) into the token contract, where the loop above pays it out. And the token's removal lock — which normally sends a withdrawer's BitCat side to the dead address — is bypassed by crediting `_haveLpAmount` from a USDT surplus sent to the pair just before a dust `addLiquidity`, letting the attacker burn the skimmed LP and keep both sides.

The attacker buys 1,000 USDT of BitCat and adds it as liquidity (5.9% of the LP supply, far more than any other listed holder), calls `rescueToken`, then sends thousands of zero-amount transfers so its reward slice compounds. It credits itself with a flash-loaned USDT surplus, burns the skimmed LP for USDT and BitCat, and sells the BitCat. No price is read or moved — a reward reserve is simply paid out to a just-arrived LP holder by forcing the distribution loop.

The whole thing is spread across blocks because BitCat divides **the third and later transfer of one `tx.origin` within one second by 1,000** (an anti-bot throttle). The zero-amount loop trips that counter after two transfers, so every value-bearing BitCat transfer that follows — the burn-receive and the sell — must land in a fresh block. That is why the real attacker used 107 separate transactions, and why this PoC advances the block between each step; it also means the drain cannot be reproduced in a single call.

## The call

```solidity
function _splitLpToken2LdxUserSecond(uint256 thisAmount) private {
    uint256 buySize = ldxUser.length;
    uint256 tokenTotal = pair.totalSupply();
    // ... cycles ten ldxUser entries per call ...
            user = ldxUser[startLdxIndex];
            rewardAmount = pair.balanceOf(user).mul(thisAmount).div(tokenTotal); // @> live balance, no record
            if(rewardAmount >= 10**15){
                pair.transfer(user, rewardAmount);                               // paid LP raises the next payment
            }
}

function _splitOtherToken2Ldx() private {
    uint256 thisAmount = pair.balanceOf(address(this));
    if(thisAmount >= 10**18){
        _splitLpToken2LdxUserSecond(thisAmount.div(5).mul(3));                   // 60% of the token's LP, every transfer
    }
}
```

`_splitOtherToken2Ldx()` runs on every transfer to the pair, including a transfer of zero, so the distribution is a free, permissionless, repeatable action. Because the reward is `pair.balanceOf(user)` at that instant, each payment the attacker receives enlarges the next one — the skim compounds until it owns almost all of the reward LP.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as BitCat
    participant P as Pair
    participant H as highFeePool
    A->>P: buy BitCat and add liquidity
    Note over B: attacker is now the largest listed LP holder
    A->>B: rescueToken with 0.1 BNB
    B->>H: move all NFT reward LP into the token
    loop thousands of zero transfers
        A->>B: transfer 0 BitCat to the pair
        B->>A: pay reward LP by current balance
    end
    A->>B: credit haveLpAmount then burn the LP
    B->>A: USDT and BitCat from the burn
    A->>P: sell the BitCat for USDT
```

## Fix

**Pay rewards on the LP a holder genuinely added, net of what it has already been paid — never on its live balance.** The exploit lives entirely in the reward basis: `pair.balanceOf(user)` counts the reward LP the user just received, so a forced distribution to the current top holder compounds without bound. Record each holder's contributed LP when it is listed (in `_transferFrom`'s add-liquidity branch, beside `ldxUser.push(from)`), and pay each holder at most its contributed share:

```diff
-                    rewardAmount = pair.balanceOf(user).mul(thisAmount).div(tokenTotal);
-                    if(rewardAmount >= 10**15){
-                        pair.transfer(user, rewardAmount);
-                    }
+                    // Reward the LP the holder actually ADDED, net of what it has
+                    // already received; reward LP it is paid must never raise the
+                    // next payment. _contributedLp[from] += lpAddAmount is recorded
+                    // in _transferFrom where the holder is pushed to ldxUser.
+                    uint256 owed = _contributedLp[user] > _rewardedLp[user]
+                        ? _contributedLp[user] - _rewardedLp[user] : 0;
+                    rewardAmount = owed.mul(thisAmount).div(tokenTotal);
+                    if(rewardAmount >= 10**15){
+                        _rewardedLp[user] += owed;
+                        pair.transfer(user, rewardAmount);
+                    }
```

**Why it stops the exploit.** The attacker contributes 207M LP. With the basis capped at the contribution and marked as paid, it is paid once on 207M and then `owed` is zero — the reward slice no longer grows with the LP it receives, so the 5,000-transfer skim collapses to a single flat pro-rata payment instead of 793M LP. The negative-control test (`testControl_NoRewardLoopNoProfit`) already shows that a buy-and-sell round trip with no distribution loop loses 67 USDT, so with the loop neutralised the attack is a net loss.

This is the minimal change that breaks the drain. A production-grade fix would use a standard reward-per-LP accumulator with per-user reward debt (so LP earns rewards continuously over time rather than being claimable by whoever forces the trigger), and would stop a free zero-amount transfer from forcing a distribution at all — for example by only running `_splitOtherToken2Ldx()` on a genuine, minimum-size swap and at most once per block. `rescueToken` should also be restricted to the owner rather than anyone who pays 0.1 BNB.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222103772229809). The BitCat token source is verified on BscScan (solc 0.8.18, 200 runs); no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-BitCat_exp -vv
```

`testExploit` runs the full sequence — buy and add liquidity, `rescueToken`, 5,000 zero-amount transfers, a flash-loaned burn, and the BitCat sell — each step in its own block, and asserts the attacker nets positive USDT (measured 3,985.806036961827371159). `testControl_NoRewardLoopNoProfit` runs the same buy-and-sell round trip without the reward loop and asserts it loses money, isolating the forced distribution as the sole source of the gain.

> **Note on the Playground.** Unlike the other December BSC incidents, BitCat has no single-call reproduction: the per-`tx.origin`, per-second `/1000` throttle forces the value-bearing transfers (buy, add-liquidity, burn-receive, sell) into separate blocks, exactly as the real 107-transaction attack did. The attack is reproduced faithfully by the offline Foundry suite with `vm.roll` / `vm.warp` between steps; a cheatcode-free `run()` in one block cannot advance the clock, so no seedless Playground build is shipped for this incident.
