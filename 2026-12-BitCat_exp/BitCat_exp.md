# BitCat — a reward reserve is paid to current LP holders by live balance, forced out by free zero-amount transfers

> **Vulnerability classes:** vuln/logic/reward-by-live-balance · vuln/access-control/unprotected-function · vuln/defi/reward-pool-drain
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 137,238,804 and `[PASS] testExploit` plus `[PASS] testControl_NoRewardLoopNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~4.3K USD.** The attacker took **854.76M of the 925.34M BitCat/USDT LP** the token held for rewards (2,600.80 USDT in, 6,942.42 USDT out across 107 transactions in seven minutes). The offline PoC (5,000 of the attack's 15,000 trigger transfers) nets **3,959.263875339606332962 USDT** and drains the pair from 15,466.89 to 11,275.61 USDT. (The suite logs 3,985.806036961827371159: it counts 26.542161622221038197 USDT that Foundry's default test-contract address already holds in the fork state.) |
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

**Distribute each unit of reward LP once: a pass over the holder list pays out only LP that arrived since the previous pass.** The loop still walks the holder list ten holders per transfer, but it now works in passes. A pass (one walk over the whole list) distributes the reward LP that arrived since the previous pass started; each listed holder gets its LP share of that amount, and a pass never pays out more than it distributes. Reward LP that has been put up once is settled and stays in the token. Four values are appended after the token's last state variable; the existing storage and the interface are unchanged.

```diff
         if(buySize > 0 && tokenTotal>0){
             if(buySize >10){
                 for(uint256 i=0;i<10;i++){
-                    if(startLdxIndex >= buySize){startLdxIndex = 0;}
+                    if(startLdxIndex >= buySize){startLdxIndex = 0;_ldxStartPass(buySize, thisAmount);}
                     user = ldxUser[startLdxIndex];
-                    rewardAmount = pair.balanceOf(user).mul(thisAmount).div(tokenTotal);
+                    rewardAmount = _ldxReward(user, startLdxIndex, thisAmount, tokenTotal);
                     if(rewardAmount >= 10**15){
                         pair.transfer(user, rewardAmount);
                     }
                     startLdxIndex += 1;
                 }
-            }else{
+            }else{ _ldxStartPass(buySize, thisAmount);
                 for(uint256 i=0;i<buySize;i++){
                     user = ldxUser[i];
-                    rewardAmount = pair.balanceOf(user).mul(thisAmount).div(tokenTotal);
+                    rewardAmount = _ldxReward(user, i, thisAmount, tokenTotal);
                     if(rewardAmount >= 10**15){
                         pair.transfer(user, rewardAmount);
                     }

     function getNftUsersize() public view returns(uint256){
         return nftUser.length;
     }
+
+    // Reward accounting for the ldx loop. New state is appended after the last variable, so the storage layout is unchanged.
+    uint256 private _ldxSettled;    // reward LP in the token that has already been put up for distribution
+    uint256 private _ldxPassReward; // reward LP the current pass over the holder list distributes
+    uint256 private _ldxPassLeft;   // how much of it the pass can still pay out
+    uint256 private _ldxPassSize;   // holders listed when the pass started; later ones wait for the next pass
+
+    // A pass is one walk over the whole holder list. It distributes the reward LP that arrived since the
+    // previous pass started (at most thisAmount, 60% of the pot, as before). LP put up once is settled and is
+    // not put up again. The first run settles the whole pot: the old loop has paid from it many times.
+    function _ldxStartPass(uint256 buySize, uint256 thisAmount) private {
+        uint256 pot = pair.balanceOf(address(this));
+        if(_ldxPassSize == 0 || _ldxSettled > pot){_ldxSettled = pot;}
+        uint256 fresh = pot - _ldxSettled;
+        if(fresh > thisAmount){fresh = thisAmount;}
+        _ldxSettled = _ldxSettled + fresh;
+        (_ldxPassReward, _ldxPassLeft, _ldxPassSize) = (fresh, fresh, buySize);
+    }
+
+    // One visit: the holder's LP share of what the current pass distributes, while the pass has it to give.
+    function _ldxReward(address user, uint256 index, uint256 thisAmount, uint256 tokenTotal) private returns(uint256 rewardAmount){
+        if(_ldxPassSize == 0){_ldxStartPass(ldxUser.length, thisAmount);}
+        if(index >= _ldxPassSize){return 0;}
+        uint256 left = _ldxPassLeft < thisAmount ? _ldxPassLeft : thisAmount;
+        rewardAmount = pair.balanceOf(user).mul(_ldxPassReward).div(tokenTotal);
+        if(rewardAmount > left){rewardAmount = left;}
+        if(rewardAmount >= 10**15){
+            _ldxPassLeft = left - rewardAmount;
+            _ldxSettled = _ldxSettled - rewardAmount;
+        }
+    }
 }
```

**Why it stops the exploit.** The skim needed the same reserve to be paid out again on every visit: each of the attacker's turns paid it `its LP balance x 60% of the pot / LP supply`, and 5,000 free zero-amount transfers gave it 22 turns, on a balance that grew with every payment. With the fix, the 798.92M LP already in the token is settled and is not paid out again. The only new reward LP in the run is the 126.41M LP that the attacker's own `rescueToken` call moves in from the highFeePool. The next pass distributes it once, and the attacker's turn pays 207.38M x 126.41M / 3,642.14M = 7.20M LP, the share any listed holder gets. Every later turn pays 0. The attacker ends with 7,197,619.67 reward LP instead of 792,921,414.67, burns it with the same flash-loan step, and finishes with 1,900.99 USDT after putting in 1,993.19: a loss of 92.20 USDT (plus the 0.1 BNB `rescueToken` fee) instead of a profit of 3,959.26 USDT.

**What it does not fix.** The loop still weighs a holder by the LP it holds when its turn comes, because the token cannot see LP transfers. One LP position moved from one listed address to the next is therefore counted at each of them. The cap on a pass bounds what that can take: in the test below, a position with a 27.3% LP share (its share of the new LP is 34.50M) is moved through 36 listed addresses and collects 125.93M of 126.41M newly arrived LP, almost all of the new LP and nothing of the reserve. Removing this needs stake that the token records itself (LP deposited into the token, with a reward-per-share accumulator), which is a redesign and not a patch; the token's existing record of added LP, `_haveLpAmount`, cannot serve, because it is 0 for four of five listed holders sampled on chain. Two other weaknesses the incident used are also left as they are: `rescueToken` is open to anyone who pays 0.1 BNB, and the liquidity-removal lock accepts a flash-loaned USDT surplus as credit.

**Provenance.** No fix from the project was found. The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222103772229809); searches for a post-mortem, a fix commit or a redeployed token returned nothing, and the token is not upgradeable. The patch is therefore derived from the [verified source](https://bscscan.com/address/0xf01a088dc56006fc7b2bb084092eb7e4b9734ca7#code), not something the project is known to have shipped. It treats the reward LP that is in the token at the change as already distributed and leaves it there; what to do with that reserve is the project's decision.

**Verified with Foundry.** The patched source ([patch/src/BitCat.sol](patch/src/BitCat.sol)) is compiled with the on-chain token's exact settings (solc 0.8.18, optimizer 200 runs; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix) and etched over BitCat at the fork block ([patch/runtime/](patch/runtime/0xf01a088dc56006fc7b2bb084092eb7e4b9734ca7.hex)). `vm.etch` replaces only the code, so the token's storage is preserved; the four new variables take slots 37 to 40, which the deployed contract never used. [test/BitCat_patch.sol](test/BitCat_patch.sol) runs the Playground exploit ([test/2026-12-BitCat.sol](test/2026-12-BitCat.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-BitCat_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsRewardLp` (control, original code) | PASS: the loop pays the attacker 792,921,414.67 LP; the reward LP reserve falls from 925,326,601.04 to 64,341,438.16; attacker nets 3,959.263875339606332962 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the loop pays the attacker 7,197,619.67 LP, once; it ends with 1,900.990810451119642424 of the 1,993.193268470330961224 USDT it put in and forwards 0; the token keeps all 798,919,209.31 LP it held, and the reserve is 917,707,284.47 |
| `test_patched_newRewardLpIsPaidOnceByLpShare` (the loop still pays holders) | PASS: the old reserve is not paid out again; 4,404,698.46 new reward LP built by a real sell is paid in the next pass to 49 listed holders, each by its LP share (76,878.66 LP in total, 54,173.12 of it to a holder who added liquidity after the change), and two more passes pay nothing |
| `test_patched_movingLpBetweenAddressesIsCappedAtNewRewardLp` (the limit above) | PASS: one position moved through 36 listed addresses takes 125,927,025.50 of 126,407,391.73 new reward LP; the 798,919,209.31 LP in the token before is untouched |

The test sends the 5,000 zero-amount transfers as 50 calls of 100 in the same block, because forge caps one call from a test at the fork's block gas limit; the state they leave is the same. The last two tests switch off the token's separate NFT-holder loop, which the fix does not touch: the offline fork state holds only the part of the NFT-holder list that the incident read.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the reward line in `_splitLpToken2LdxUserSecond`, which now calls `_ldxReward`; the patched run also records transfer 359 of the 5,000, the one turn on which the attacker is paid.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-BitCat_exp -vv
```

`testExploit` runs the full sequence — buy and add liquidity, `rescueToken`, 5,000 zero-amount transfers, a flash-loaned burn, and the BitCat sell — each step in its own block, and asserts the attacker nets positive USDT. The suite logs 3,985.806036961827371159, computed as the test contract's final USDT balance minus what it was funded with; 26.542161622221038197 USDT of that was already at the test contract's address before the run, so the attack itself nets 3,959.263875339606332962. `testControl_NoRewardLoopNoProfit` runs the same buy-and-sell round trip without the reward loop and asserts it loses money, isolating the forced distribution as the sole source of the gain.

> **Note on the Playground.** Unlike the other December BSC incidents, BitCat has no single-call reproduction: the per-`tx.origin`, per-second `/1000` throttle forces the value-bearing transfers (buy, add-liquidity, burn-receive, sell) into separate blocks, exactly as the real 107-transaction attack did. The Playground therefore replays the attack as seven calls with the block number and the clock advanced between them, the same way the offline Foundry suite does with `vm.roll` / `vm.warp`. One of the 5,000 zero-amount transfers is recorded; the other 4,999 run before the next step without being recorded, so the result is the full one and the page takes a few minutes to load. The replay nets **3,959.263875339606332962 USDT**, which is 26.542161622221038197 USDT less than the figure the suite logs: Foundry's default test-contract address already holds exactly that much USDT in the fork state and the suite's flash-loan callback spends from it, while the contract deployed in the Playground starts with none.
