# HoldSafe price-manipulation referral drain — oracle pricing of stake value and rewards from a manipulable DEX spot route

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/oracle/spot-price · vuln/defi/flash-loan-attack · vuln/logic/price-calculation
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The vulnerable contract `Hold_Safe` is verified on BscScan and was fetched into [sources/Hold_Safe_2496b8/Hold_Safe.sol](sources/Hold_Safe_2496b8/Hold_Safe.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~4,824.96 USD (6.9668 WBNB net profit, [output.txt:1565](output.txt)) |
| **Vulnerable contract** | Hold_Safe (staking) — [`0x2496b87189d5ae18d4d83b8a7039b0c8a07d98d4`](https://bscscan.com/address/0x2496b87189d5ae18d4d83b8a7039b0c8a07d98d4) |
| **Attacker EOA** | [`0x0a4125690753b6cc82cadbca0f0899eb2025acb0`](https://bscscan.com/address/0x0a4125690753b6cc82cadbca0f0899eb2025acb0) |
| **Attack contract** | [`0x8b6dc9db598ecc3aa36d3eddebe9a9dd36e2bd7d`](https://bscscan.com/address/0x8b6dc9db598ecc3aa36d3eddebe9a9dd36e2bd7d) (historical) |
| **Attack tx** | [`0xa9b4cead820eaa750d72cd4ba4ba4d926c2db867746c637a1642ea4ab9721399`](https://bscscan.com/tx/0xa9b4cead820eaa750d72cd4ba4ba4d926c2db867746c637a1642ea4ab9721399) |
| **Chain / block / date** | BSC (BNB Smart Chain) / 51,758,376 / 2025-06 |
| **Compiler** | Solidity `^0.8.26` (verified on BscScan) |
| **Bug class** | Stake size and referral reward are both priced via PancakeSwap `getAmountsOut` on a spot HS/WBNB/USDT route, so a one-block flash-loan reserve move makes cheap, attacker-controlled HS count as a large USDT position and entitles referral rewards paid back out in HS. |

## TL;DR

Hold_Safe is a BSC staking/"donation" contract: a user calls `Stake(usdtAmount, referrer)` to "donate" a USDT-denominated amount (capped at `maximumDeposit = 2000 USDT`). The contract does not actually move USDT. Instead it calls `getTokenAmountFromUSDT(usdtAmount)`, which queries the PancakeSwap router's `getAmountsOut` over the **live** HS→WBNB→USDT spot route, pulls that many HS tokens from the staker, and books the full `usdtAmount` as the stake. Referral rewards are likewise computed in USDT and paid later, in HS, via the same spot oracle.

That single design choice is the whole bug. The attacker flash-borrowed 224 WBNB from the DODO WBNB pool and swapped it all into the tiny HS/WBNB pair. With the HS reserves crushed, `getAmountsOut` reported that a 2,000-USDT position cost only ~0.0000757 HS per quote ([output.txt:1789](output.txt), `Donated` `param1 = 75696682800000`). The attacker then deployed 70 throwaway `StakeHelper` contracts in a referral chain; each one staked "2,000 USDT" for the price of a few hundred-billionths of an HS token, while the chain paid each referrer 200 / 60 / 40 / 20 / 20... USDT-denominated rewards (`RewardPaid`, [output.txt:1831](output.txt)ff).

Because rewards are claimed in HS via the same still-inflated oracle, the contract handed over large HS token amounts from its own balance, which the attacker immediately sold back to WBNB through the still-distorted pair. Net of the 224 WBNB flash-loan repayment (224.0224 WBNB, `FLASH_WBNB_REPAY`), the attacker kept **6.966823475297369214 WBNB** ([output.txt:1565](output.txt)), roughly **4,824.96 USD** at the time.

The exploit is fully permissionless: no privileged role, no governance, no waiting period — only a flash loan and the on-chain spot oracle the contract chose to trust.

## Background — what Hold_Safe does

Hold_Safe markets itself as a "decentralized collaborative distribution" / staking contract around the HS token (`0xf83Aa05D3D7A6CA2DcE8a5329F7D1BE879b215F0`). Its core primitive is `Stake(usdtAmount, referrer)`:

- `usdtAmount` is clamped to `[5, 2000]` USDT (`minimumDeposit`, `maximumDeposit`) but **no USDT ever moves**. USDT is just the unit of account.
- The contract converts the requested USDT amount into an HS token amount on the fly via `getTokenAmountFromUSDT`, and `transferFrom`s that many HS tokens from the staker into itself (`Hold_Safe.sol:370-372`).
- It books a `reward = usdtAmount * 1500 / 10000` (15%) and a `maxWithdraw = reward * 20` (`maxClaims`), unlocking linearly over 15-day windows through `Claim`.
- It also runs a 10-level referral tree: `calculateReferrerRewards` walks up the referrer chain, crediting each ancestor a USDT-denominated bonus scaled by a fixed `levels[]` table (`1000, 300, 200, 100, 100, 100, 50, 50, 50, 50` per `denominator=10000`), i.e. level 1 gets 10% of the stake, level 2 gets 3%, etc. (`Hold_Safe.sol:542-603`). These rewards sit in `referrerRewards[addr]` and are withdrawn later as HS tokens via `Rewards()`.

The flaw is that both "how many HS tokens equal 2,000 USDT" and "how many HS tokens equal a 200-USDT referral reward" are answered by the same PancakeSwap spot `getAmountsOut` call over a low-liquidity HS/WBNB pair. Whoever can move that pair's reserves for one block controls both numbers.

## The vulnerable code

Both pricing functions read the live PancakeSwap spot price with no TWAP, no bound, and no sanity check. From [sources/Hold_Safe_2496b8/Hold_Safe.sol](sources/Hold_Safe_2496b8/Hold_Safe.sol):

### Spot-price conversion used everywhere

```solidity
function getTokenAmountFromUSDT(uint256 usdtAmount)
    public
    view
    returns (uint256)
{
    IPancakeRouter pancakeRouter = IPancakeRouter(router);
    address bnbAddress = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c; // WBNB
    address usdtAddress = 0x55d398326f99059fF775485246999027B3197955; // USDT
    uint256 value1 = quoteUSDTFactor; // 1e16 (a 0.01 USDT probe)

    // Conversion path: USDT -> BNB -> TOKEN  (the LIVE spot route)
    address[] memory path = new address[](3);
    path[0] = usdtAddress;
    path[1] = bnbAddress;
    path[2] = tokenAddress;

    uint256[] memory amounts = pancakeRouter.getAmountsOut(value1, path);
    uint256 AmountValue = (amounts[2] * usdtAmount) / quoteUSDTFactor;
    return AmountValue;
}
```

`getUSDTFromTokenAmount` is the mirror image over the reverse route (`tokenAddress → WBNB → USDT`, `Hold_Safe.sol:385-409`). Both are pure spot reads.

### Stake books the full USDT figure, pulls tokens at the inflated price

```solidity
function Stake(uint256 usdtAmount, address referrer) external whenNotPaused {
    require(usdtAmount >= minimumDeposit, "Minimum value reached");
    require(usdtAmount <= maximumDeposit, "Maximum value reached");
    ...
    uint256 reward = ((usdtAmount) * rewardPercentage) / denominator; // 15% of 2000 = 300 USDT

    address validReferrer = (referrer != address(0) &&
        maxWithdraw[referrer] >= (thresholds[0]))
        ? referrer : defaultWallet;
    referrers[msg.sender] = validReferrer;
    calculateReferrerRewards(usdtAmount, validReferrer);

    uint256 maximumWithdraw = (usdtAmount * rewardPercentage / denominator) * maxClaims;
    maxWithdraw[msg.sender] += maximumWithdraw;
    ...
    uint256 tokenAmount = getTokenAmountFromUSDT(usdtAmount);            // <-- spot oracle
    require((IERC20(tokenAddress).balanceOf(msg.sender) >= tokenAmount), "Do not try to fool me.");
    IERC20(tokenAddress).transferFrom(msg.sender, address(this), tokenAmount);
    ...
}
```

Note the comment "Do not try to fool me." — the contract tries to guard against cheap-token staking by checking the staker's balance, but it does not verify that the *value* of the tokens pulled actually corresponds to a real, manipulation-resistant USDT figure. It trusts the spot route entirely.

### Rewards are paid back out through the same oracle

```solidity
function Rewards() external nonReentrant {
    require(maxWithdraw[msg.sender] > 0 || msg.sender == defaultWallet,
        "You reached maximum withdraw");
    uint256 reward = referrerRewards[msg.sender];      // denominated in USDT
    require(reward > 0, "No rewards to claim");

    if (msg.sender != defaultWallet) {                 // deplete maxWithdraw budget
        uint256 maxWithdrawal = maxWithdraw[msg.sender];
        if (maxWithdrawal >= reward) { maxWithdraw[msg.sender] -= reward; }
        else { reward = maxWithdrawal; maxWithdraw[msg.sender] = 0; }
    }
    safeTransfer(msg.sender, getTokenAmountFromUSDT(reward)); // <-- spot oracle, again
    referrerRewards[msg.sender] = 0;
    ...
}
```

The attacker's HS-funded referral rewards are converted to an HS transfer amount by querying the *same* live pair. While the pair is still inflated from the flash swap, the same USDT figure buys many more HS tokens — so the contract ships out its own HS balance at a bargain exchange rate.

## Root cause — why it was possible

1. **Spot AMM price used as the source of truth for stake sizing.** `getTokenAmountFromUSDT` calls `router.getAmountsOut` over the live HS/WBNB/USDT route with no TWAP, no staleness check, and no min/max price bound. Anyone who can move the HS/WBNB reserves for a single block sets the "USDT value" of any HS transfer.
2. **Reward payouts reuse the same spot oracle in the same direction.** `Rewards()` converts a USDT-denominated referral reward into HS tokens via `getTokenAmountFromUSDT` — the identical, manipulable call. There is no temporal separation: the pair can be held distorted across both the `Stake` and `Rewards` calls inside one transaction.
3. **Unbounded, attacker-built referral tree funded from cheap stakes.** `calculateReferrerRewards` walks up to 10 referrer levels and credits USDT-denominated bonuses (level 1 = 10% of stake, etc.) purely as a function of the `usdtAmount` argument, with no per-actor identity, KYC, or self-referral guard beyond a single-step "Circular reference detected" check (`referrer != previousReferrer`). An attacker who mints N fresh staker contracts in a chain controls the entire upline and harvests every level.
4. **No flash-loan defense and no reentrancy/timestamp coupling between price and payout.** The whole loop — borrow WBNB, pump HS, stake cheaply, claim inflated-HS rewards, dump HS — completes atomically in one transaction. `nonReentrant` on `Rewards` does not help because each helper is a distinct contract and `Stake` is not even guarded.
5. **"Do not try to fool me" is a balance check, not a value check.** It only requires the staker to hold the (now-tiny) computed HS amount; it never asserts that the tokens transferred in are worth anything near the booked USDT figure.

## Preconditions

- **Permissionless**: any externally owned account or contract can call `Stake` and `Rewards`; no role, allowlist, or governance action is needed.
- **Flash loan required**: the attacker needs temporary capital to distort the HS/WBNB reserves. The PoC simulates the DODO WBNB pool flash by having the test impersonate the pool and transfer 224 WBNB (`FLASH_WBNB_AMOUNT`) to the attack contract, then repaying 224.0224 WBNB (`FLASH_WBNB_REPAY`, a 1% fee) at the end. On-chain this was a DODO flash swap.
- **Low-liquidity HS/WBNB pair**: a few hundred WBNB of buy pressure is enough to make `getAmountsOut` report that 2,000 USDT of HS costs only a dust amount of tokens. This was the actual on-chain state at block 51,758,376.

## Attack walkthrough (with on-chain numbers from the trace)

Setup. The test forks BSC at block `51_758_376` and impersonates the DODO WBNB pool (`0x172fcD41E0913e95784454622d1c3724f546f849`) to lend 224 WBNB to a fresh `HoldSafeAttack` contract.

| Step | Action | On-chain evidence |
|---|---|---|
| 1 | Receive 224 WBNB flash loan into `HoldSafeAttack`. | `Transfer ... DODO WBNB pool → HoldSafeAttack ... 224000000000000000000` ([output.txt:1620](output.txt)) |
| 2 | Swap **all 224 WBNB → HS** via PancakeSwap `swapExactTokensForTokensSupportingFeeOnTransferTokens` on WBNB→HS. | `swapExactTokensForTokensSupportingFeeOnTransferTokens(224e18, 1, [WBNB, HS], ...)` ([output.txt:1626](output.txt)); pair emits `Sync(reserve0: 256827139864858367155, reserve1: 5080248702341750)` ([output.txt:1656](output.txt)) |
| 3 | Attacker receives **~33,368.77 HS** (after fees/burn). | `Transfer ... HS/WBNB pair → HoldSafeAttack ... value 33368767355577024` ([output.txt:1644](output.txt)) |
| 4 | Deploy `StakeHelper` #1. Fund it with `FIRST_HELPER_FUNDING = 33,368,767,355,577,024` (≈ all HS). Call `Stake(2000 USDT, address(0))` from it. | `Donated(param0: StakeHelper#1, param1: 75696682800000 [≈0.0000757 HS], ..., param3: 300000000000000000000 [300 USDT reward], param4: defaultWallet)` ([output.txt:1789](output.txt)) — i.e. a "2,000 USDT" stake was satisfied by **0.0000757 HS**. |
| 5 | Loop 69 more `StakeHelper`s, each funding itself with the recycled HS and calling `Stake(2000 USDT, previousHelper)`. Each call builds the referral chain and pays upline: `RewardPaid(referrer, 1, 200 USDT)`, `(referrer, 2, 60 USDT)`, `(…, 3, 40 USDT)`, `(…, 4, 20 USDT)`, `(…, 5, 20 USDT)`, … | e.g. `RewardPaid(..., 1, 200000000000000000000)` ([output.txt:1831](output.txt)); full tiered payout at [output.txt:2095-2099](output.txt). 458 `RewardPaid` events total. |
| 6 | Claim accumulated `referrerRewards` for the first 57 helpers via `Rewards()`, each time receiving HS valued against the still-distorted pair, then immediately `swapExactTokensForTokensSupportingFeeOnTransferTokens` HS→WBNB. | Reward HS converted and dumped back to WBNB across many `Rewards()` + swap pairs in the trace. |
| 7 | Repay flash loan: **224.0224 WBNB** back to DODO pool. | `assertEq(WBNB.balanceOf(DODO_WBNB_POOL), dodoWbnbBefore + (FLASH_WBNB_REPAY - FLASH_WBNB_AMOUNT))` passes; pool balance `18325471287397384007032` ([output.txt:tail](output.txt)). |
| 8 | Forward the surplus to the attacker EOA. | `Attacker After exploit WBNB Balance: 6.966823475297369214` ([output.txt:1565](output.txt)) |

Profit/loss accounting (per the PoC's own assertions):

- Flash borrowed: 224.000000000000000000 WBNB
- Flash repaid: 224.022400000000000000 WBNB (fee 0.0224 WBNB)
- Attacker before: 0 WBNB ([output.txt:1564](output.txt))
- Attacker after: **6.966823475297369214 WBNB** ([output.txt:1565](output.txt))
- Net profit ≈ 6.97 WBNB ≈ **4,824.96 USD** (≈ 693 USD/WBNB at the time)

## Diagrams

Attack sequence:

```mermaid
sequenceDiagram
    participant A as Attacker EOA
    participant C as HoldSafeAttack
    participant D as DODO WBNB pool
    participant P as Pancake HS/WBNB pair
    participant S as Hold_Safe staking
    participant H as 70x StakeHelper chain

    A->>D: flash borrow 224 WBNB
    D->>C: transfer 224 WBNB
    C->>P: swap 224 WBNB -> HS (pumps HS price)
    P-->>C: ~33,368.77 HS
    Note over C,H: HS/WBNB reserves now distorted<br/>getTokenAmountFromUSDT reports<br/>2000 USDT costs ~0.0000757 HS
    loop 70 helpers
        C->>H: deploy helper, fund with recycled HS
        H->>S: Stake(2000 USDT, previousHelper)
        S-->>H: book 2000 USDT stake<br/>credit referral upline in USDT<br/>pull only ~0.0000757 HS
        H-->>C: return leftover HS
    end
    loop 57 claims
        C->>H: claimRewards()
        H->>S: Rewards() -> HS paid via inflated oracle
        S-->>H: large HS payout
        H-->>C: forward HS
        C->>P: swap HS -> WBNB (pair still distorted)
        P-->>C: WBNB
    end
    C->>D: repay 224.0224 WBNB
    C->>A: forward surplus WBNB (~6.9668)
```

Why the spot oracle is exploitable:

```mermaid
flowchart TD
    A[Stake 2000 USDT] --> B{getTokenAmountFromUSDT}
    B --> C[router.getAmountsOut on LIVE HS/WBNB/USDT]
    C --> D{Pair distorted by flash swap?}
    D -- no --> E[token cost = fair HS amount]
    D -- yes --> F[token cost = dust HS amount]
    F --> G[Stake records full 2000 USDT<br/>and credits 200/60/40/20... USDT referral rewards]
    G --> H[Rewards converts reward USDT -> HS via same live oracle]
    H --> I[Contract pays out many HS tokens<br/>for a USDT figure that cost almost nothing]
    I --> J[Attacker dumps HS -> WBNB<br/>repays flash, keeps surplus]
```

## Remediation

1. **Never size stakes or payouts from a manipulable spot AMM price.** Use a manipulation-resistant oracle (TWAP over a long window, or a Chainlink-style feed) and bound the acceptable price move per block. If no reliable oracle exists, denominate stakes directly in the token actually being transferred (HS), not in a USDT figure derived from the same pair.
2. **Decouple the value-in from the value-out.** If stake accounting uses a spot price, payout (`Claim`, `Rewards`) must use a *different, lagged, or time-averaged* price so a one-block distortion cannot be harvested in the same transaction. At minimum, snapshot the price at stake time and require a delay (well beyond one block) before any reward priced off a fresh quote.
3. **Add explicit flash-loan / same-transaction defenses.** Reject `Stake`/`Rewards` calls that occur in the same block as a large reserve move on the pricing pair, or enforce a per-staker cooldown and a global per-block stake cap.
4. **Fix the referral economics.** Cap the number of self-referrals and the total referral payout per stake (e.g. total referral bonus must be < `reward`), require distinct, pre-registered, non-contract referrers, or remove the multi-level tree. The current `levels[]` table lets a chain of N fresh contracts capture 10% + 3% + 2% + 1% + 1% + … of every stake with no real referral having occurred.
5. **Convert the "fool me" guard into a real value check.** Instead of only `balanceOf(msg.sender) >= tokenAmount`, verify on `Stake` that the HS tokens pulled in are worth at least `usdtAmount` under a *non-manipulated* oracle, and reconcile total HS held by the contract against total USDT-denominated liabilities on every payout.

## Fix

**Refuse to price HS off an HS/WBNB pair that was traded in the same block.**
`getTokenAmountFromUSDT()`, the USDT-to-HS conversion that `Stake()`, `Claim()` and `Rewards()`
all go through, now reads the HS/WBNB pair's `blockTimestampLast` before asking the router for a
quote and reverts if the pair's reserves already moved in the current block. It uses the
`IPancakePair` interface the verified file already declares. Nothing else changes: no storage
slot, no constructor change, no interface change.

```diff
         path[1] = bnbAddress;
         path[2] = tokenAddress;
 
+        // Refuse to quote off HS/WBNB reserves that already moved in this block,
+        // so a same-transaction (flash-loan) swap cannot set the HS price.
+        (, , uint32 pairUpdatedAt) = IPancakePair(0x8720862A4fB7e1CBAcfb42Cb32C9EB4F5E84e403).getReserves();
+        require(pairUpdatedAt != uint32(block.timestamp), "HS price moved this block");
+
         // Calls the router to calculate the number of tokens
         uint256[] memory amounts = pancakeRouter.getAmountsOut(value1, path);
         uint256 AmountValue = (amounts[2] * usdtAmount) / quoteUSDTFactor;
```

**Why it stops the exploit.** The attack only pays because the 224 WBNB swap that pumps HS and
the 70 stakes priced off that pump happen in one transaction, funded by a flash loan. The swap
sets the pair's `blockTimestampLast` to the current block, so the first `Stake()` reverts with
`HS price moved this block` before any stake is booked. The whole transaction unwinds: the
attacker gains 0 WBNB and `Hold_Safe` keeps all 474,410,405.82 HS, where the original code lost
437,134,825.38 HS of them and paid the attacker 6.9668 WBNB. In any later block the quote again
comes from the reserves the block started with; an honest 2,000 USDT stake at the fork block's
price costs 37,284,604.34 HS, against 756,966.83 HS per stake in the attack (about 2%).

**Provenance.** No post-mortem, fix commit or patched redeploy of `Hold_Safe` was found; the only
public source is the [Defimon alert](https://t.me/defimon_alerts/1320). The fix is ours and
implements remediation item 3 above. A time-weighted price (item 1) would also stop an attacker
who holds the pump across blocks with their own capital, but it needs price observations the
deployed contract never stored, so it cannot run on the fork state. The check covers only the
thin HS/WBNB pair: the deep WBNB/USDT pair is traded nearly every block and cannot be moved this
far. One cost: a stake, claim or reward withdrawal reverts in a block where someone already
traded HS/WBNB (the HS token's own liquidity swaps count too) and has to be resent. HS has 8
decimals (`Token.sol`: `decimals()` returns 8), so the token amounts earlier on this page that
read the raw values as 18-decimal figures are off by 10^10: the attacker bought about 333.7
million HS, and each "2,000 USDT" stake pulled 756,966.83 HS, not 0.0000757 HS.

**Verified with Foundry.** The patched source ([patch/src/Hold_Safe.sol](patch/src/Hold_Safe.sol))
is compiled with the on-chain contract's exact compiler settings and etched over the live
`Hold_Safe` at the fork block
([patch/runtime/](patch/runtime/0x2496b87189d5ae18d4d83b8a7039b0c8a07d98d4.hex)).
[test/HoldSafe_patch.sol](test/HoldSafe_patch.sol) runs the PoC's `HoldSafeAttack` against both
versions (deployed with CREATE2, because the fork state already has code at the test contract's
first CREATE address):

```bash
_shared/run_poc.sh 2025-06-HoldSafe_exp --match-path test/HoldSafe_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsHoldSafe` (control, original code) | PASS: 70 stakes booked, attacker +6.966823475297369214 WBNB, `Hold_Safe` HS 474,410,405.82 → 37,275,580.44 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `HS price moved this block`; attacker +0 WBNB, no stake booked, `Hold_Safe` keeps 474,410,405.82 HS |
| `test_patched_stakeAndReferralRewardStillWork` (functionality) | PASS: a 2,000 USDT stake pulls exactly the quoted 37,284,604.34 HS; a referred 500 USDT stake credits the referrer 50 USDT, paid out by `Rewards()` as 932,115.11 HS in a later block |
| `test_patched_quoteRefusedOnlyInTheTradedBlock` (functionality) | PASS: after a 1 WBNB buy the quote is refused for the rest of that block and served again from the next block |

The PoC's own `testExploit()` fails on this fork state with `CreateCollision` before and after
the patch (it deploys the attack contract with plain CREATE); the patch test above is the control.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Hold_Safe`. "Go to the fix" jumps to the new `require` in
`getTokenAmountFromUSDT()`, where the first `Stake()` reverts.

## How to reproduce

The PoC runs **fully offline** using the shared anvil harness from the committed `anvil_state.json` — no RPC needed.

```bash
./_shared/run_poc.sh 2025-06-HoldSafe_exp -vvvvv
```

- **Chain / fork block**: BSC (chain id 56), block `51,758,376` (loaded from the committed `anvil_state.json`; the PoC's `createSelectFork("http://127.0.0.1:8546", 51_758_376)` targets the local anvil instance spun up by `run_poc.sh`).
- **Expected result**: the suite passes — `[PASS] testExploit()` ([output.txt:1562](output.txt)), with the balance log:

  ```
  Attacker Before exploit WBNB Balance: 0.000000000000000000
  Attacker After exploit WBNB Balance: 6.966823475297369214
  ```

  and the two closing assertions both satisfied: DODO pool balance restored to `original + (224.0224 − 224)` WBNB, and attacker profit `> 5 WBNB`.

The local run matches the on-chain attack tx: flash-borrow WBNB, pump HS, stake 70 cheap "2,000 USDT" positions through a self-built referral chain, claim referral rewards in HS, dump HS back to WBNB, repay the flash loan, and keep the surplus.

*Reference: [Telegram alert — defimon_alerts/1320](https://t.me/defimon_alerts/1320).*
