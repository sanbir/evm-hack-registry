# OSN Exploit — One Liquidity Position Was Counted 100 Times for Dividends

> **Vulnerability classes:** vuln/accounting/double-count · vuln/logic/reward-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated PoCs
> that do not compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/OSN_810f4C/OSN.sol](sources/OSN_810f4C/OSN.sol).

---

## Key info

| | |
|---|---|
| **Loss (this tx)** | **+1,757.97 USDT** net to the attacker; **~12,163 USDT** of sell-tax dividends siphoned into attacker-controlled contracts in a single transaction. Total campaign loss across all txs ≈ **$109K** (per SlowMist). |
| **Vulnerable contract** | `OSN` token — [`0x810f4C6AE97BCC66DA5Ae6383CC31BD3670f6d13`](https://bscscan.com/address/0x810f4C6AE97BCC66DA5Ae6383CC31BD3670f6d13#code) (and its `DividendTracker` at `0x8E474Bc29fb9a884b1fc297B0b4BBC465700a571`) |
| **Victim pool / dividend source** | USDT/OSN PancakeSwap-V2 pair `0x4EEDdCc7C8714A684311F8b01154B5686A0f612f`; sell-tax USDT routed to the `DividendTracker` |
| **Flash-loan source** | PancakeSwap-V3 USDT pool `0x46Cf1cF8c69595804ba91dFdd8d6b960c9B0a7C4` (`flash()`) |
| **Attacker EOA** | `0x835b45d38cbdccf99e609436ff38e31ac05bc502` |
| **Attacker contract (this PoC)** | the test contract `ContractTest` + 100 CREATE2 `Money` helper contracts |
| **Attack tx** | [`0xc7927a68464ebab1c0b1af58a5466da88f09ba9b30e6c255b46b1bc2e7d1bf09`](https://app.blocksec.com/explorer/tx/bsc/0xc7927a68464ebab1c0b1af58a5466da88f09ba9b30e6c255b46b1bc2e7d1bf09) (one of three; setup txs are `0xbf22eabb…`, `0x69c64b22…`) |
| **Chain / block / date** | BSC / 38,474,365 / May 5, 2024 |
| **Compiler** | OSN: Solidity v0.8.19, optimizer 200 runs |
| **Bug class** | After a liquidity removal, the dividend share is set to the **whole LP balance** of the account, including LP tokens that someone else only lent to it. If the LP tokens move on, the share stays |

---

## TL;DR

The OSN token collects a fee when it is sold. The fee goes to people who provide liquidity, as dividends in USDT. The token keeps a list: *how much liquidity
does each account have?*

The list isn't updated when LP tokens (the receipts for liquidity) are simply **sent** to another account. But if an account removes a tiny amount of liquidity, the
token looks at its current LP balance and writes down **all** of it.

So one position can be written down many times:

1. The attacker borrows 500,009 USDT, buys OSN and provides liquidity. They get **53,032 LP tokens**.
2. They create 100 helper contracts with a tiny bit of liquidity each.
3. They send all 53,032 LP tokens to helper 1. It removes a tiny amount, and the list says "helper 1: 53,032" ([output.txt:7033](output.txt)). It sends the
   LP tokens back.
4. They do the same with helpers 2 to 100. The list now contains the same position **100 times**: 5,303,215 LP. That is **93%** of all shares.
5. They remove their liquidity, and sell OSN many times. This creates 13,053 USDT of dividends.
6. The helpers receive 93% of it, **12,163 USDT**. After all costs, 1,757.97 USDT is left.

The attacker did this in several transactions. The whole loss was about $109,000.

---

## Background — what OSN does

- **Fee:** a sale of OSN costs 3.5% and an additional part of the amount. The contract changes this to USDT.
- **Dividends:** the USDT goes to the `DividendTracker`. It divides each payment by the shares on its list.
- **Shares:** the token itself reports them with `setBalance(account, LP amount)`. It does this inside its transfer function, because each
  time liquidity is added or removed, OSN tokens move.

| At the start | Value |
|---|---:|
| Pool | 324,960 USDT and 737,118 OSN |
| All shares on the list | 388,040 |
| Accounts on the list | 234 |
| Dividends that wait for payment | 0 |

There was nothing to take at the start. The attacker created the dividends with their own sales.

---

## The vulnerable code

### 1. Removing liquidity copies the whole LP balance

```solidity
if (from == uniswapV2Pair) {
    removeLPLiquidity = _strictCheckBuy(amount);
    if (removeLPLiquidity > 0) {
        ...
        uint256 blp = IUniswapV2Pair(uniswapV2Pair).balanceOf(to);     // ⚠️ all LP tokens that are here right now
        _userInfo[to].lpAmount = blp;
        try lpDividendTracker.setBalance(payable(to), blp) {} catch {}
    }
}
```
([OSN.sol:1633-1646](sources/OSN_810f4C/OSN.sol#L1633-L1646), shortened)

Adding liquidity is counted correctly. There, only the new amount is added ([OSN.sol:1620-1632](sources/OSN_810f4C/OSN.sol#L1620-L1632)).

### 2. A transfer of LP tokens isn't noticed

LP tokens belong to the PancakeSwap pool and not to OSN. If they are sent from one account to another, no OSN code runs. So the share of the sender isn't reduced.

### 3. `setBalance` pays at once

```solidity
function setBalance(address payable account, uint256 newBalance) external onlyOwner {
    ...
    processAccount(account, true);      // pays the dividends that are due
}
```
([OSN.sol:2087-2102](sources/OSN_810f4C/OSN.sol#L2087-L2102))

This made it possible to do everything in one transaction. But the shares would be just as wrong if the payment came later.

---

## Root cause — why it was possible

**A share may be counted for one account only.** To make sure of this, the token would have to know each movement of LP tokens. It can't. So a balance that is read at one
moment says nothing about the next moment.

| | LP tokens that exist | Shares on the list |
|---|---:|---:|
| Other people | 388,040 | 388,040 |
| Attacker, honest count | 53,032 | 53,032 (**12%** of all) |
| Attacker, after the trick | 53,032 | 100 × 53,032 = 5,303,215 (**93%** of all) |

With 12%, the attack loses money, because the attacker pays all the fees and gets only a small part back. With 93% it wins.

**About other explanations.** The public analyses of SlowMist and Verichains name the missing holding time and the missing check for contracts as the cause. Both would make this
attack harder. But they don't remove the double counting: the attacker could prepare the helpers earlier (they did this in the real attack) or use normal
accounts instead of contracts. That is why we give the double counting as the main cause.

---

## Preconditions

- LP tokens can be sent freely, as with every PancakeSwap V2 pool.
- An account can remove a very small amount of liquidity.
- Sales create new dividends at once.
- Money for a large position: a flash loan of 500,009 USDT with a fee of 250 USDT.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | Result |
|---|---|---|---|
| 0 | Flash loan | [:24](output.txt) | 500,009.46 USDT |
| 1 | Buy OSN, 7 times | [:63-243](output.txt) | 70,000 OSN |
| 2 | Add liquidity | [:274-296](output.txt) | 53,032.15 LP |
| 3 | Send a little USDT and OSN to 100 addresses | | So that the helpers can add liquidity |
| 4 | Create 100 helpers. Each adds a tiny amount of liquidity | [:1337-6980](output.txt) | Share: 0.00000000000008 LP each |
| 5 | For each helper: send 53,032 LP, let it remove 35,524 units of LP (almost nothing), send the LP back | [:7008-12107](output.txt) | Share: **53,032.15 LP each** |
| 6 | Remove the attacker's own liquidity, then buy and sell OSN 10 times | [:12147-13972](output.txt) | 13 payments, 13,053.43 USDT of dividends |
| 7 | Each helper adds a tiny amount again and forwards its USDT | [:13977-20202](output.txt) | 12,163.42 USDT |
| 8 | Repay the flash loan | | 500,259.46 USDT |

After step 6, the attacker has **no liquidity at all** in the pool. The helpers still get dividends for 5.3 million LP.

### Why split across 100 contracts?

Each account can be on the list only once. So one more copy of the position needs one more account:

| Helpers | Shares of the attacker | Part of all dividends |
|---:|---:|---:|
| 1 | 53,032 | 12% |
| 10 | 530,321 | 58% |
| **100** | **5,303,215** | **93%** |

### Profit accounting (USDT)

| Item | USDT |
|---|---:|
| Dividends created by the attacker's sales | 13,053.43 |
| Part for the 100 helpers (93.2%) | 12,163.42 |
| Losses in trades, token fees and flash loan fee (250) | −10,405.45 |
| **Profit** | **1,757.97** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant H as Helper 1 … 100
    participant P as USDT/OSN pool
    participant T as OSN token
    participant D as Dividend list

    A->>P: add liquidity
    P-->>A: 53,032 LP
    loop for each of the 100 helpers
        A->>H: send 53,032 LP
        H->>P: remove a tiny amount
        P->>T: OSN transfer to the helper
        T->>D: helper has 53,032 LP
        H-->>A: send the LP back
    end
    A->>P: remove all liquidity
    A->>P: buy and sell OSN 10 times
    P->>D: 13,053 USDT of dividends
    D-->>H: 12,163 USDT (93%)
    H-->>A: 12,163 USDT
```

### State evolution of the dividend tracker

```mermaid
flowchart LR
    S0["Before<br/>others: 388,040"] --> S1["Attacker adds liquidity<br/>+ 1 position"]
    S1 --> S2["After helper 1<br/>+ 1 copy"]
    S2 --> S3["After helper 100<br/>+ 100 copies = 5,303,215"]
    S3 --> S4["Attacker removes liquidity<br/>the 100 copies stay"]
    style S3 fill:#ffcdd2,stroke:#c62828
    style S4 fill:#ffcdd2,stroke:#c62828
```

### Which LP tokens count?

```mermaid
flowchart TD
    R["An account removes liquidity"] --> Q{"How large is its share now?"}
    Q -- "original code" --> B["All LP tokens in the account,<br/>also borrowed ones"]
    B --> X(["The same LP counts many times"])
    Q -- "patched code" --> K["At most: LP it added itself<br/>minus LP it removed"]
    K --> Y(["Borrowed LP doesn't count"])
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style X fill:#ffcdd2,stroke:#c62828
    style K fill:#c8e6c9,stroke:#2e7d32
    style Y fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **500,009 USDT:** buys 70,000 OSN and pays the USDT side of a large position.
- **100 helpers:** more helpers mean a larger part of the dividends, but also more gas. This transaction already needs about 280 million gas.
- **35,524:** the smallest useful amount of LP to remove. The pool must pay out at least a little, so that the token notices a removal.
- **10 rounds of trades:** create the dividends.

---

## Remediation

1. **Count only liquidity that the account added itself**, minus what it removed. This is the fix below.
2. **Or let users deposit their LP tokens** in a staking contract. Then a token can be in one place only, and the count is always correct.
3. **Pay for time.** Dividends for liquidity that existed only for a moment make no sense. This is good additional protection, but it doesn't correct the double counting.
4. **Check the total.** The sum of all shares must never be larger than the number of existing LP tokens. Here it was about 13 times as large.

---

## Fix

**Cap the LP-remove dividend share at the LP the provider actually added.** When liquidity is
removed, `_transfer` used to set the receiver's dividend share to its whole current LP balance,
including LP it had just been handed by a plain transfer. The patched branch takes the smaller of
that balance and the LP the receiver added through the router minus the LP it is removing. Nothing
else changes: same storage layout, same interface, same `DividendTracker`.

```diff
                 uint256 blp = IUniswapV2Pair(uniswapV2Pair).balanceOf(to);
+                // share = LP still held, but never more than LP added minus LP removed
+                uint256 keptLp = _userInfo[to].lpAmount > removeLPLiquidity
+                    ? _userInfo[to].lpAmount - removeLPLiquidity
+                    : 0;
+                if (blp > keptLp) blp = keptLp;
                 _userInfo[to].lpAmount = blp;
                 try lpDividendTracker.setBalance(payable(to), blp) {} catch {}
```

**Why it stops the exploit.** The attack does not rely on the instant payout alone. Its multiplier
is step 5: the attacker's single 53,032 LP position is passed to each of the 100 `Money` helpers in
turn, each helper removes a 35,524-wei sliver, and OSN registers the helper's momentary LP balance
(~53,032 LP) as its dividend share before the LP moves on. One position ends up counted 100 times,
so the helpers hold almost all tracker shares while the attacker's own sells fund the dividends.
With the fix each helper's share is only the dust LP its constructor added (tens of thousands of
wei), and the attacker's own share drops to zero when it removes its liquidity. The sell-tax USDT
from the 10 buy/sell rounds now goes to the real LPs, the helpers' `cc()` calls collect dust, and
the attacker is left short of the 500,259.46 USDT it owes the flash pool: the final repayment
reverts with `BEP20: transfer amount exceeds balance` and the whole transaction is undone.

**Provenance.** Derived; no fix commit, patched redeploy or code-level post-mortem from OSN was
found. The public analyses,
[SlowMist's alert](https://twitter.com/SlowMist_Team/status/1787330586857861564) (the source
DeFiHackLabs cites) and [Verichains' deep dive](https://blog.verichains.io/p/deep-dive-110000-osn-token-exploit),
both blame the reward tracker for not checking the LP hold time or whether the receiver is a
contract; neither describes a fix by the OSN team. The patch instead removes the mechanism the PoC actually uses, a dividend share taken from a
transferable LP balance. Other remedies would not do that on their
own: without the instant payout in `setBalance` the inflated shares would still be paid out later
by `process()`; a hold time keyed to a holder's first LP add would not stop the real attack, whose
helpers added their dust liquidity in two earlier transactions; an EOA-only rule only spreads the
same LP hand-off over attacker-owned EOAs and several transactions. The `DividendTracker` (created
by OSN's constructor, no separately verified source) is left unchanged.

**Verified with Foundry.** The patched source ([patch/src/OSN.sol](patch/src/OSN.sol)) is compiled
with the on-chain contract's exact compiler settings and etched over the live OSN token at the fork
block ([patch/runtime/](patch/runtime/0x810f4c6ae97bcc66da5ae6383cc31bd3670f6d13.hex)).
[test/OSN_patch.sol](test/OSN_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2024-05-OSN_exp --disable-block-gas-limit -vv
```

`--disable-block-gas-limit` is needed with current Foundry: the attack uses 250-280M gas and the
forked BSC block's gas limit is about 140M (without the flag both attack runs stop at ~138M gas). The original `testExploit` needs the flag too and passes with it (attacker ends with 1,757.97 USDT).

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: attacker ends with 1,757.965321175890383526 USDT |
| `test_vulnerable_lpHandoffInflatesShare` (control, original code) | PASS: a helper that held a 6,950.64 LP position for one call keeps a 6,950.64 dividend share |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; attacker 0 USDT; tracker USDT, pair USDT and tracker share supply unchanged |
| `test_patched_lpHandoffGivesNoShare` (patched code) | PASS: the same helper's share is 39,115 wei (its own dust LP) |
| `test_patched_addAndRemoveLiquidityTracksShare` (functionality) | PASS: an honest LP adds 6,950.64 LP, removes half, receives its tokens and keeps a share equal to the 3,475.32 LP it still holds |

**No in-browser replay.** This page has no EVM Playground, so there is no Patched mode to try here; the Foundry test above is what verifies the fix.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many unrelated PoCs
that fail to compile under a single `forge build`):

```bash
_shared/run_poc.sh 2024-05-OSN_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 38,474,365). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block. The default public
  OnFinality endpoint rate-limited (HTTP 429) and was swapped out.
- Result: `[PASS] testExploit()` with attacker USDT going from 0 to **1,757.97**.

Expected tail:

```
Ran 1 test for test/OSN_exp.sol:ContractTest
[PASS] testExploit() (gas: 280162338)
Logs:
  [Begin] Attacker USDT before exploit: 0.000000000000000000
  465822571215194760376243 67549900000000000000000
  53032149968871952596029
  [End] Attacker USDT after exploit: 1757.965321175890383526
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: SlowMist tweet — https://twitter.com/SlowMist_Team/status/1787330586857861564 ;
BlockSec explorer — attack tx `0xc7927a68…`. Bug class: reward-distribution accounting (no hold-time / no
contract exclusion / instant payout on LP-add).*
