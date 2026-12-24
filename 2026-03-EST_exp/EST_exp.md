# EST Exploit — After Each Sale, the Token Burns EST Out of Its Own Pool

> **Vulnerability classes:** vuln/defi/pair-reserve-desync · vuln/logic/reward-calculation · vuln/oracle/spot-price

> One-line summary: an attacker uses a flash loan to over-fund the `BNBDeposit` reward contract with EST tokens (via PancakeSwap `skim()` and direct swaps), abuses its `balance × lpShare / totalLP` proportional `claimToken` payout to mint itself ~17M EST nearly for free, then dumps that EST to drain the **entire WBNB side** of the EST/WBNB pool — walking off with the pool's original honest liquidity.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not all compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [BNBDeposit.sol](sources/BNBDeposit_E71547/BNBDeposit.sol) and [ESTToken.sol](sources/ESTToken_D4524B/ESTToken.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **150.16 WBNB** (~150.2 WBNB per the incident header) — the entire WBNB reserve of the EST/WBNB PancakeSwap pair |
| **Vulnerable contracts** | `BNBDeposit` — [`0xE71547170c5ad5120992B85Cf1288FAb23d29A61`](https://bscscan.com/address/0xE71547170c5ad5120992B85Cf1288FAb23d29A61#code) (proportional reward payout) and `ESTToken` — [`0xD4524Be41cd452576aB9FF7b68a0b89aF8498a91`](https://bscscan.com/address/0xD4524Be41cd452576aB9FF7b68a0b89aF8498a91#code) (LP-burn / pendingSellBurn) |
| **Victim pool** | EST/WBNB pair — [`0x74986cD86CAf54961dd70eEdcAF7cB3FE813c0B9`](https://bscscan.com/address/0x74986cD86CAf54961dd70eEdcAF7cB3FE813c0B9) (`token0 = WBNB`, `token1 = EST`) |
| **Attacker EOA / contract** | [`0xCF300DE6F177ec10DB0d7f756ced3Ae2D2203BFd`](https://bscscan.com/address/0xCF300DE6F177ec10DB0d7f756ced3Ae2D2203BFd) (the PoC reproduces with an EIP-7702-delegated EOA) |
| **Flash-loan source** | `Moolah` — [`0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C`](https://bscscan.com/address/0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C) (20,000 WBNB, no fee) |
| **Attack tx** | [`0x2f1c33eaaaace728f6101ff527793387341021ef465a4a33f53a0037f5bd1626`](https://bscscan.com/tx/0x2f1c33eaaaace728f6101ff527793387341021ef465a4a33f53a0037f5bd1626) |
| **Chain / block / date** | BSC / fork at block **89,060,336** (attack tx in block 89,060,337) / ~2026-03-27 |
| **Compiler** | Solidity v0.8.31, optimizer enabled, 200 runs |
| **Bug class** | The token burns tokens **out of the liquidity pool** after a sale and calls `sync()`. Anyone can repeat this until the pool has almost no EST left. A reward that is calculated from the contract's own balance gave the attacker the EST for it |

---

## TL;DR

EST wants to become rarer with each sale. So the token remembers how much EST was sold, and at the next transfer it **deletes** the same amount from the PancakeSwap pool.
The pool gets nothing for it. Its WBNB stays, but its EST becomes less, so the price goes up.

A transfer to the pool is already enough to count as a "sale". No real sale has to happen.

1. The attacker borrows 20,000 WBNB without a fee.
2. They make 29 small deposits in `BNBDeposit`, a contract that pays rewards in EST. This gives them a share.
3. They buy 823.8 million EST for 400 WBNB, and let the pool send them directly **to `BNBDeposit`**. The reward depends on the EST balance of this contract. So the
   attacker can claim **17.1 million EST** ([output.txt:5983](output.txt)).
4. They spend the remaining 19,591 WBNB in the same way. Now the pool has 20,150.96 WBNB and 9.2 million EST.
5. They send some EST to the pool and take it out again with `skim()`. They repeat this **100 times**. Each time, the token deletes 10% of the EST in the pool. At the end,
   **244 EST** are left, and still 20,150.96 WBNB ([output.txt:11086](output.txt)).
6. They sell 6.46 million EST and get **20,150.16 WBNB**, almost everything ([output.txt:11129](output.txt)).
7. They repay the loan. The profit is **150.16 WBNB**.

---

## Background — what the protocol does

There are two contracts and one PancakeSwap pool (WBNB and EST).

### `ESTToken` ([source](sources/ESTToken_D4524B/ESTToken.sol))

- Each normal transfer costs a fee of 5%.
- **Normal accounts can't buy.** `swapsEnabled` is `false` at this block, so a transfer from the pool to a normal account stops with `no start`
  ([:466-470](sources/ESTToken_D4524B/ESTToken.sol#L466-L470)). `BNBDeposit` is an exception.
- After a sale, the token burns EST out of the pool.
- Whoever sends exactly 1 EST to `BNBDeposit` claims their reward.

### `BNBDeposit` ([source](sources/BNBDeposit_E71547/BNBDeposit.sol))

- `deposit()` takes up to 0.3 BNB. It uses 62% of it to buy EST and to provide liquidity. The user gets a share.
- The reward is a part of all the EST in this contract. A user may claim at most five times the value of their deposit, in USDT.

| At the start | Value |
|---|---:|
| Pool | 154.57 WBNB and 1,154,036,807 EST |
| EST in `BNBDeposit` | about 10,044,135 |

---

## The vulnerable code

### 1. A burn that takes tokens from the pool

```solidity
if (_pendingSellBurn > 0 && !ammPairs[from] && uniswapV2Pair != address(0) && _tTotal > minSupply) {
    uint256 burnAmount = _pendingSellBurn;
    _pendingSellBurn = 0;
    uint256 pairBalance = _tOwned[uniswapV2Pair];
    uint256 maxBurn = pairBalance / 10;                       // at most 10% each time, but no limit for the repetitions
    if (burnAmount > maxBurn) { burnAmount = maxBurn; }
    ...
    _tOwned[uniswapV2Pair] = _tOwned[uniswapV2Pair].sub(burnAmount);     // ⚠️ from the pool
    _tTotal = _tTotal.sub(burnAmount);
    emit Transfer(uniswapV2Pair, address(0), burnAmount);
    IUniswapV2Pair(uniswapV2Pair).sync();                                 // ⚠️ the pool accepts the loss
}
```
([ESTToken.sol:418-437](sources/ESTToken_D4524B/ESTToken.sol#L418-L437), shortened)

The comment in the source calls this a "delayed burn of the last sale". It is delayed so that the burn doesn't disturb the sale itself.

### 2. Each transfer to the pool counts as a sale

```solidity
if (isSell) {
    _pendingSellBurn += transferAmount;
}
```
([ESTToken.sol:508-511](sources/ESTToken_D4524B/ESTToken.sol#L508-L511))

`isSell` only means: the receiver is the pool, and it isn't an addition of liquidity. The token doesn't know if a swap follows. The attacker takes the tokens out with `skim()` instead. So the
pool gets nothing new, but the burn is still planned.

### 3. The reward uses the current balance

```solidity
uint256 contractBalance = token.balanceOf(address(this));       // anyone can increase this
uint256 claimable = contractBalance * info.lpAmount / totalLP;
uint256 claimValueUSDT = _getTokenValueInUSDT(claimable);       // price from the pool at this moment
```
([BNBDeposit.sol:314-341](sources/BNBDeposit_E71547/BNBDeposit.sol#L314-L341), shortened)

---

## Root cause — why it was possible

**The burn deletes EST that belongs to the liquidity providers, and anyone can trigger it as often as they like.**

In a pool, the price is the ratio of both sides. If one side is deleted without a payment, the other side becomes much too cheap to buy. Here is what one round of the loop does:

| Action | EST in the pool | EST of the attacker |
|---|---:|---:|
| Start of round 1 | 9,199,687 | |
| Send EST to the pool | +919,969 | −968,388 (with 5% fee) |
| `skim(BNBDeposit)`: take them out again | −919,969 | |
| Next transfer: the burn | **−919,969** | |
| Result | 8,279,718 | |

**What did the reward do?** BlockSec names it as the second cause, and it is a real bug. The attacker needed EST, but buying was blocked. So the reward was the way to get them. But the reward
alone doesn't make a profit:

| The attacker sells all 17.1 million EST … | They get | They have paid for EST |
|---|---:|---:|
| right after the claim (pool: 559.96 WBNB) | about 26 WBNB | 400 WBNB |
| after the big purchase, without the burn loop (pool: 20,150.96 WBNB) | about 12,860 WBNB | 19,991 WBNB |
| **after the burn loop** | **20,150.16 WBNB** (with only 6.46 million EST) | 19,991 WBNB |

The first two values are our calculation with the formula of the pool. Only the burn turns the loss into a profit.

**About `tx.origin == user`.** The claim only allows normal accounts and no contracts. The attacker used EIP-7702, which lets a normal account run contract code. They could also have sent each
step as a separate transaction. So this check is no real protection.

---

## Preconditions

- A sale burns EST from the pool (always active as long as the total supply is above the minimum).
- A share in `BNBDeposit`: 29 deposits of 0.3 BNB.
- 20,000 WBNB for a short time. Moolah lends them without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | WBNB in the pool | EST in the pool |
|---|---|---|---:|---:|
| 0 | Start | [:1609](output.txt) | 154.57 | 1,154,036,807 |
| 1 | Flash loan of 20,000 WBNB | [:1642](output.txt) | | |
| 2 | 29 deposits of 0.3 BNB | [:1665](output.txt) | 159.96 | 1,154,036,807 |
| 3 | 400 WBNB → 823,778,573 EST, sent to `BNBDeposit` | [:5962](output.txt) | 559.96 | 330,258,234 |
| 4 | Send 1 EST to `BNBDeposit` and get 17,115,786 EST | [:5970-5988](output.txt) | 559.96 | 330,258,234 |
| 5 | 19,591 WBNB → 321,058,547 EST, sent to `BNBDeposit` | [:6030](output.txt) | 20,150.96 | 9,199,687 |
| 6 | 100 times: send EST, `skim`, burn | [:6050-11086](output.txt) | 20,150.96 | **244** |
| 7 | Sell 6,463,803 EST | [:11129](output.txt) | **0.80** | 6,140,858 |
| 8 | Repay the loan | [:11137](output.txt) | | |

### Profit accounting (WBNB)

| Item | WBNB |
|---|---:|
| Flash loan | 20,000.00 |
| For the deposits | −9.00 |
| Two purchases of EST | −19,991.00 |
| Final sale | +20,150.16 |
| Repayment | −20,000.00 |
| **Profit** | **+150.16** |

The pool lost 153.77 WBNB. That was the money of the liquidity providers.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant D as BNBDeposit
    participant P as EST/WBNB pool
    participant T as EST token

    A->>D: 29 deposits of 0.3 BNB
    A->>P: 400 WBNB
    P->>D: 823.8 million EST
    A->>D: send 1 EST = claim the reward
    D-->>A: 17.1 million EST
    A->>P: 19,591 WBNB
    P->>D: 321 million EST
    loop 100 times
        A->>P: send some EST ("sale")
        A->>P: skim: move it to BNBDeposit
        T->>P: burn 10% of the pool's EST and sync
    end
    Note over P: 20,150.96 WBNB and 244 EST
    A->>P: 6.46 million EST
    P-->>A: 20,150.16 WBNB
```

### Pool / state evolution

```mermaid
flowchart LR
    S0["Start<br/>154.57 WBNB<br/>1,154 million EST"] --> S1["After both purchases<br/>20,150.96 WBNB<br/>9.2 million EST"]
    S1 -->|"100 burns of 10%"| S2["20,150.96 WBNB<br/>244 EST"]
    S2 -->|"sale of 6.46 million EST"| S3["0.80 WBNB<br/>6.14 million EST"]
    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S3 fill:#ffcdd2,stroke:#c62828
```

### The flaw: what a "sale" does to the pool

```mermaid
flowchart TD
    A["Attacker sends EST to the pool"] --> B["Token notes: burn this amount later"]
    B --> C["skim takes the EST out again"]
    C --> D{"Next transfer"}
    D -- "original code" --> E["Burn the noted amount<br/>from the pool, then sync"]
    E --> F(["Less EST, same WBNB:<br/>the price goes up"])
    F -->|"repeat"| A
    D -- "patched code" --> G(["Normal transfer.<br/>The pool keeps its EST"])
    style E fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style F fill:#ffcdd2,stroke:#c62828
    style G fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **20,000 WBNB:** the attacker buys almost all the EST out of the pool with it. After that, fewer rounds of burning are needed.
- **29 × 0.3 BNB:** the reward is limited to five times the value of the deposits. More deposits allow a larger reward.
- **1 EST:** exactly this amount starts the claim ([ESTToken.sol:519-521](sources/ESTToken_D4524B/ESTToken.sol#L519-L521)).
- **`balance × 10 / 95`:** after the fee of 5%, exactly 10% of the pool's EST arrives. This is the largest amount that one burn may delete.
- **100 rounds:** 0.9 to the power of 100 is about 0.00003. So almost nothing is left.

---

## Remediation

1. **Never burn tokens out of the pool.** If a sale should reduce the supply, burn a part of the amount that the seller sends. This is the fix below.
2. **Calculate rewards from recorded income** and not from `balanceOf(this)`. EST that somebody just sent there must not count.
3. **Don't take the price for the limit from the pool at this moment.** Use the average over some time or a value that is stored at the deposit.
4. **Look at `autoBurnLiquidityPairTokens()` too.** It also deletes EST from the pool ([:526-558](sources/ESTToken_D4524B/ESTToken.sol#L526-L558)). It is small and only possible once per hour, but it is the same mistake.
5. **Don't use `tx.origin` to keep contracts out.** Since EIP-7702, a normal account can also run code.

---

## Fix

**Stop burning sold EST out of the pair's balance.** `ESTToken._transfer()` no longer records a
`_pendingSellBurn` when EST is sent to the pair, and no longer burns that amount out of the
EST/WBNB pair (followed by `sync()`) on the next transfer. Nothing else changes: `_pendingSellBurn`
stays declared (now unused), so the storage layout is the same, and the interface is unchanged.
This is remediation item 1 above.

```diff
         require(!_blackList[from], "The address is blacklisted");
         require(!_blackList[to], "The address is blacklisted");
 
-        // 执行上一笔卖出的延迟销毁（只在非买入时触发，避免sync破坏K值）
-        if (_pendingSellBurn > 0 && !ammPairs[from] && uniswapV2Pair != address(0) && _tTotal > minSupply) {
-            uint256 burnAmount = _pendingSellBurn;
-            _pendingSellBurn = 0;
-            uint256 pairBalance = _tOwned[uniswapV2Pair];
-            uint256 maxBurn = pairBalance / 10; // 最多销毁pair余额的50%，保证交易深度
-            if (burnAmount > maxBurn) {
-                burnAmount = maxBurn;
-            }
-            // 确保销毁后总量不低于下限
-            if (_tTotal.sub(burnAmount) < minSupply) {
-                burnAmount = _tTotal.sub(minSupply);
-            }
-            if (burnAmount > 0) {
-                _tOwned[uniswapV2Pair] = _tOwned[uniswapV2Pair].sub(burnAmount);
-                _tTotal = _tTotal.sub(burnAmount);
-                emit Transfer(uniswapV2Pair, address(0), burnAmount);
-                IUniswapV2Pair(uniswapV2Pair).sync();
-            }
-        }
+        // Fix: no deferred "sell burn" out of the pair. Burning EST straight from the pair's balance
+        // and then calling sync() deleted reserve without paying anything out (x*y=k broken).
 
         bool isAddLdx;
         if (to == uniswapV2Pair) {
@@
             takeFee = false;
         }
 
-        bool isSell = ammPairs[to] && !isAddLdx;
-
         if (!_isExcludedFromFee[from] && !_isExcludedFromFee[to]) {
@@
             emit Transfer(from, to, transferAmount);
             emit Transfer(from, feeWallet, feeAmount);
-
-            // 非白名单卖出：记录待销毁数量（扣税后进入pair的部分）
-            if (isSell) {
-                _pendingSellBurn += transferAmount;
-            }
         } else {
```

**Why it stops the exploit.** The attacker's WBNB comes back only because the skim loop shrinks the
pool's EST side: each round's donation counts as a sell, and the next transfer burned about 10% of
the pair's EST and synced, while the pool's 20,150.96 WBNB stayed put. With the fix nothing is
burned, so the EST reserve stays at 9,199,687 after the big buy, and every round costs the attacker
another 968,388 EST. The claim still pays the attacker 17,115,786 EST, but after 17 rounds only
about 653,000 EST are left. The 18th transfer reverts with `SafeMath: subtraction overflow`, the
20,000-WBNB flash loan unwinds, and the pool keeps its 154.57 WBNB.

**Provenance.** [BlockSec's incident analysis](https://blocksec.com/blog/weekly-web3-security-incident-roundup-mar-23-mar-29-2026)
names two causes: `BNBDeposit` computes the claim from its own EST balance and the EST spot price,
and EST's burn mechanism burns tokens out of the pool so an attacker can shrink its reserves. No
fix commit, patched redeploy or project post-mortem was found, so this code fix is ours. It removes
the second cause, the one that takes the LPs' WBNB. `BNBDeposit`'s balance-proportional,
spot-priced claim (remediation items 2-3) is not changed. On its own it does not drain the pool,
but it is still worth fixing. The hourly 0.08% `autoBurnLiquidityPairTokens()` also burns from the
pair. It is rate-limited, the attack does not depend on it, and it is left as is.

**Verified with Foundry.** The patched source ([patch/src/ESTToken.sol](patch/src/ESTToken.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live `ESTToken`
at the fork block ([patch/runtime/](patch/runtime/0xd4524be41cd452576ab9ff7b68a0b89af8498a91.hex)).
[test/EST_patch.sol](test/EST_patch.sol) runs the PoC's own `Attacker` contract against both
versions. Its `setUp` switches forge to Prague with the `setEvmVersion` cheatcode for the EIP-7702
delegation; the folder's `foundry.toml` says `cancun`. The test deploys
`Attacker` with CREATE2 because the plain CREATE address already has code in `anvil_state.json`.
That collision is also why `test/EST_exp.sol` fails offline.

```bash
_shared/run_poc.sh 2026-03-EST_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPoolWBNB` (control, original code) | PASS: attacker profit 150.157862314223097198 WBNB; pool WBNB 154.57 → 0.80 |
| `test_vulnerable_transferAfterSellBurnsFromPair` (control, original code) | PASS: after a 500,000-EST sell, a plain transfer burns 475,000 EST out of the pair |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `SafeMath: subtraction overflow`; attacker 0 WBNB; pool WBNB (154.57), EST, reserves and EST supply unchanged |
| `test_patched_sellThenTransferLeavesPairIntact` (functionality) | PASS: a 500,000-EST sell pays 0.0634 WBNB; the next transfer delivers 95% to the recipient and takes 0 EST from the pair |
| `test_patched_depositStillAddsLiquidity` (functionality) | PASS: a `maxDeposit()`-sized `BNBDeposit.deposit()` still buys EST, adds liquidity and credits 268.43 LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the second skim round, where the
original token burned EST out of the pair and the patched token makes a plain transfer.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project:

```bash
_shared/run_poc.sh 2026-03-EST_exp -vvvvv
```

- **RPC:** a **BSC archive** endpoint is required (fork block 89,060,336). `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block. `evm_version = 'cancun'` is required for the EIP-7702 `vm.signAndAttachDelegation` cheatcode used to bypass the EOA guard.
- **Local imports copied in:** `basetest.sol` and `tokenhelper.sol` (siblings of the original test under `src/test/`) were copied into the project root so `import "../basetest.sol"` resolves; the shared `interface.sol` is at the project root.
- **Result:** `[PASS] testExploit()` with the attacker's WBNB balance going `0 → 150.157862314223097198`.

Expected tail:

```
Ran 1 test for test/EST_exp.sol:EST_exp
[PASS] testExploit() (gas: 13788325)
  Attacker Before exploit WBNB Balance: 0.000000000000000000
  Attacker After exploit WBNB Balance: 150.157862314223097198
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: DeFiHackLabs — EST / BNBDeposit, BSC, ~150.2 WBNB. Trace: [output.txt](output.txt). Sources: [BNBDeposit.sol](sources/BNBDeposit_E71547/BNBDeposit.sol), [ESTToken.sol](sources/ESTToken_D4524B/ESTToken.sol), [PancakePair.sol](sources/PancakePair_74986c/PancakePair.sol).*
