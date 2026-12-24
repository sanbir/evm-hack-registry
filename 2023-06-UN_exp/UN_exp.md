# UN Token Exploit — Every Sell Burns the Pool's Own Tokens → `skim()` Loop Drains the Pair

> **Vulnerability classes:** vuln/defi/pair-reserve-desync · vuln/logic/incorrect-order-of-operations

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo
> contains many unrelated PoCs that fail to whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [UN.sol](sources/UN_1aFA48/UN.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$13,412 — **13,412.36 BUSD** profit drained from the UN/BUSD PancakeSwap pair |
| **Vulnerable contract** | `UN` token — [`0x1aFA48B74bA7aC0C3C5A2c8B7E24eB71D440846F`](https://bscscan.com/address/0x1aFA48B74bA7aC0C3C5A2c8B7E24eB71D440846F#code) |
| **Victim pool** | UN/BUSD pair (`swapPair`) — [`0x5F739a4AdE4341D4AEe049E679095BcCbe904Ee1`](https://bscscan.com/address/0x5F739a4AdE4341D4AEe049E679095BcCbe904Ee1) |
| **Flash-loan source** | DODO `DPPOracle` — [`0xFeAFe253802b77456B4627F8c2306a9CeBb5d681`](https://bscscan.com/address/0xFeAFe253802b77456B4627F8c2306a9CeBb5d681) |
| **Attacker EOA** | [`0xf84efa8a9f7e68855cf17eaac9c2f97a9d131366`](https://bscscan.com/address/0xf84efa8a9f7e68855cf17eaac9c2f97a9d131366) |
| **Attacker contract** | [`0x98e241bd3be918e0d927af81b430be00d86b04f9`](https://bscscan.com/address/0x98e241bd3be918e0d927af81b430be00d86b04f9) |
| **Attack tx** | [`0xff5515268d53df41d407036f547b206e288b226989da496fda367bfeb31c5b8b`](https://bscscan.com/tx/0xff5515268d53df41d407036f547b206e288b226989da496fda367bfeb31c5b8b) |
| **Chain / block / date** | BSC / 28,864,173 / June 8, 2023 (`blockTimestampLast = 1686054150`) |
| **Compiler** | Solidity v0.8.17, optimizer 200 runs |
| **Bug class** | The token burns UN out of the pair and calls `sync()` each time someone sends UN to the pair |

> SlowMist / MetaTrust pegged the headline loss higher (~$26K) because they counted the gross UN siphoned; the *net realized* profit reproduced here is **13,412.36 BUSD**.

---

## TL;DR

Each time someone sent UN to its trading pool, the token destroyed some of the pool's own UN: 40% of the amount sent. The sender could then take most of their tokens back with `skim()`. By repeating this, the attacker removed most of the UN from the pool, which made UN look scarce and expensive, and then sold UN for 13,412 BUSD more than they had paid.

1. The attacker borrows 29,100 BUSD in a free flash loan and buys 85,077 UN from the UN/BUSD pair.
2. They send 79,122 UN to the pair with a plain `transfer`. Before the tokens move, UN's
   [`_swapBurn`](sources/UN_1aFA48/UN.sol#L887-L894) burns **31,649 UN from the pair** and calls `sync()`, so the pair records
   the lower balance ([output.txt:82-90](output.txt)).
3. The attacker's UN arrives after that `sync()`, so the pair sees it as extra. `skim()` gives extra tokens to
   anyone who asks. The attacker gets back 66,593 UN; the rest went to transfer fees.
4. They do this three times. The attacker's UN falls from 85,077 to 54,328, but the pair's recorded UN falls much
   faster, from 95,432 to 21,473. The pair's BUSD stays at 59,366.
5. They sell the remaining UN for 42,512 BUSD and repay the loan. Profit: **13,412.36 BUSD**.

---

## Background — what UN does

`UN` ([source](sources/UN_1aFA48/UN.sol)) is a deflationary fee-on-transfer ERC20 with referral
("`Refer`") and staking-reward bolt-ons. Its constructor mints 10,000,000 UN and wires up several
privileged addresses ([UN.sol:706-721](sources/UN_1aFA48/UN.sol#L706-L721)):

- `market = 0x760FcC8A…` — fee wallet
- `stake` (set later via `setStake`) — receives reward fees and gets a `sendReward()` callback
- `swapPair` (set via `setSwapPair`) — the **fee-charged** AMM pair (the victim here, `0x5F739a…`)
- `pancakePair` (set via `setPancakePair`) — a second AMM pair with a *different*, lighter fee schedule

The `_transfer` override ([UN.sol:787-861](sources/UN_1aFA48/UN.sol#L787-L861)) branches on which
pair is the counterparty. The fee-exempt fast-path (`isFeeExempt[from] || isFeeExempt[to]`) is *not*
taken for the pair, so all pair interactions run the taxed branches.

The on-chain state at the fork block (from the trace):

| Parameter | Value |
|---|---|
| Pair `token0` / `reserve0` | **UN**, 186,912.58 UN ([output.txt:40](output.txt)) |
| Pair `token1` / `reserve1` | **BUSD**, 30,265.80 BUSD ([output.txt:40](output.txt)) |
| `minTotalSupply` | 100,000 UN (`setMinTotalSupply(10_0000 * 1e18)`) |
| Burned from the pair on each transfer to it | **40% of the amount sent** |
| Buy-side fee (`from == swapPair`) | 7% (3% stake + 1% contract + 3% market) |
| Sell-side fee (`to == swapPair`) | 9.5% (3.3% stake + 1% contract + 3.2% market + 2% burn/refer) |

---

## The vulnerable code

### 1. `_swapBurn` destroys the pool's UN (the bug)

```solidity
function _swapBurn(uint amount) private lockTheSwap {
    if (balanceOf(address(this)) > 0)
        super._transfer(address(this), swapPair, balanceOf(address(this)));
    if (totalCirculation() > minTotalSupply() + (amount * 40) / 100) {
        super._burn(swapPair, (amount * 40) / 100);   // ⚠️ burns the pair's tokens, not the sender's
    }
    ISwapPair(swapPair).sync();                       // the pair accepts the lower balance
}
```
[UN.sol:887-894](sources/UN_1aFA48/UN.sol#L887-L894)

A Uniswap V2 pair sets its price from the two balances it has recorded. Burning UN from the pair and calling
`sync()` lowers the UN side without touching the BUSD side. UN becomes more expensive, although nobody bought any.

### 2. It runs before the sender's tokens arrive

```solidity
function _transfer(address from, address to, uint256 amount) internal override {
    // ...
    if (swapPair != address(0) && to == swapPair && !_inSwapAndLiquify) {
        _swapBurn(amount);                            // ⚠️ first: burn and sync
    }
    // ...
    } else if (to == swapPair) {
        uint256 every = amount.div(1000);
        // ... 9.5% in fees, paid by the sender ...
        super._transfer(from, to, amount - every * 95);   // then: 90.5% reaches the pair
    }
```
[UN.sol:797-799](sources/UN_1aFA48/UN.sol#L797-L799), [UN.sol:817-842](sources/UN_1aFA48/UN.sol#L817-L842)

`_transfer` assumes that a transfer to the pair is a sale. It doesn't have to be. The sender may take the tokens
back.

### 3. `skim()` returns the tokens

```solidity
function skim(address to) external {   // sends out whatever is above the recorded reserves
    _safeTransfer(token0, to, balanceOf(pair, token0) - reserve0);
    _safeTransfer(token1, to, balanceOf(pair, token1) - reserve1);
}
```
(simplified from the PancakeSwap pair)

The `sync()` ran before the transfer, so all the UN that arrived is above the recorded reserve. `skim()` is a
standard function and works as designed. It lets the attacker trigger the burn without giving up their tokens.

---

## Root cause — why it was possible

**Anyone could make UN burn the pool's tokens, at a price far below the damage.** `_swapBurn` burns 40% of the
amount sent from the *pair's* balance, for any transfer to the pair.

Compare what one round costs each side, using round 1:

| | UN |
|---|---:|
| Attacker sends to the pair | 79,121.67 |
| Attacker gets back with `skim()` | 66,592.75 |
| **Attacker's cost** (transfer fees) | **12,528.92** |
| **Burned from the pair** | **31,648.67** |

The attacker loses about 16% of what they send, and the pool loses 40% of it. After three rounds the attacker still
has 64% of their UN, while the pair has less than a quarter of its own.

The fees on their own are not the problem. On a buy, the fee parts and the buyer's 93% add up to exactly the amount
the pair pays out, and the pair reads its balance afterwards. Its records match its balance: 95,431.87 UN in both
([output.txt:69-73](output.txt)).

UN also has a timed burn, `burnSwapPool` ([UN.sol:875-886](sources/UN_1aFA48/UN.sol#L875-L886)), which burns 1% of the pair at
most once every 43,000 seconds. The attack does not use it.

---

## Preconditions

- UN's `swapPair` is a live PancakeSwap-V2 pair with non-trivial reserves (186,912 UN / 30,265 BUSD here).
- UN's circulating supply is above its 100,000 UN minimum, so `_swapBurn` is active.
- The attacker is a normal address. `_swapBurn` runs for any sender.
- The pair exposes the standard permissionless `skim()` / `swap()` / `sync()`.
- Working BUSD capital to open the cycle — obtained for **zero cost** via the DODO `DPPOracle.flashLoan`
  ([UN_exp.sol:38](test/UN_exp.sol#L38), [interface.sol:1849](interface.sol#L1849)) and repaid in the same tx.

No timing gate, no privileged role, no governance step — purely permissionless.

---

## Attack walkthrough (with on-chain numbers from the trace)

The pair's `token0 = UN` (`reserve0`), `token1 = BUSD` (`reserve1`). All figures below are read directly
from the `Sync` / `Swap` events and `balanceOf` static-calls in [output.txt](output.txt). The entire body
runs inside `DPPFlashLoanCall` ([UN_exp.sol:45-66](test/UN_exp.sol#L45-L66)).

| # | Step | Pair UN reserve | Pair BUSD reserve | Attacker UN | Source |
|---|------|----------------:|------------------:|------------:|--------|
| 0 | **Flash loan** 29,100 BUSD from `DPPOracle` | 186,912.58 | 30,265.80 | 0 | [output.txt:31-40](output.txt) |
| 1 | **Buy** — transfer 29,100.01 BUSD to pair, `swap(91,480.71 UN, 0)`. The attacker receives 93%, after a 7% fee | 95,431.87 | 59,365.81 | **85,077.06** | [output.txt:49-81](output.txt) |
| 2a | **Sell-in #1** — `UN.transfer(pair, 79,121.67)` (93% of holdings). **31,648.67 UN burned from the pair**, `sync()`, then 71,605.11 UN arrives | 64,746.20 | 59,365.81 | 5,955.39 | [output.txt:82-93](output.txt) |
| 2b | **`skim(self)` #1** — pair UN balance 136,351.31 vs reserve → returns **66,592.75 UN** | 64,746.20 | 59,365.81 | **72,548.15** | [output.txt:115-144](output.txt) |
| 3a | **Sell-in #2** — `UN.transfer(pair, 65,293.33)` (90% of holdings). 26,117.33 UN burned from the pair, `sync()` | 40,136.13 | 59,365.81 | 7,254.81 | [output.txt:145-156](output.txt) |
| 3b | **`skim(self)` #2** — pair UN balance 99,226.60 → returns **59,090.47 UN** | 40,136.13 | 59,365.81 | **62,208.95** | [output.txt:178-207](output.txt) |
| 4a | **Sell-in #3** — `UN.transfer(pair, 49,767.16)` (80% of holdings). 19,906.86 UN burned from the pair, `sync()` | 21,473.11 | 59,365.81 | 12,441.79 | [output.txt:208-219](output.txt) |
| 4b | **`skim(self)` #3** — pair UN balance 66,512.39 → returns **45,039.28 UN** | 21,473.11 | 59,365.81 | **54,328.32** | [output.txt:241-272](output.txt) |
| 5 | **Final sell** — `UN.transfer(pair, 54,328.32)` then `swap(0, 42,512.36 BUSD)`. This transfer burns another 21,731.33 UN, which leaves only 689.85 UN in the pair before the attacker's UN arrives | ~49,857 | 16,853.45 | 0 | [output.txt:273-321](output.txt) |
| 6 | **Repay** flash loan 29,100 BUSD to `DPPOracle` | — | — | — | [output.txt:322-327](output.txt) |

**What `skim()` returns.** In round 1 the pair's reserve is 64,746.20 UN after the burn and `sync()`. The
attacker's 71,605.11 UN then arrives, so the pair holds 136,351.31 UN ([output.txt:116](output.txt)). `skim()` sends
out the difference, 71,605.11 UN, and 7% of that goes to the buy-side fee. The attacker receives 66,592.75 UN. That
is **less** than they sent. The gain comes from the pool's smaller UN reserve, not from extra tokens.

### Profit / loss accounting (BUSD)

| Direction | Amount (BUSD) | Source |
|---|---:|--------|
| Flash-loaned in (cost-free, repaid) | 29,100.00 | [output.txt:31](output.txt) |
| Spent — initial buy (BUSD → pool) | 29,100.01 | [output.txt:43](output.txt) |
| Received — final sell (pool → attacker) | 42,512.36 | [output.txt:307](output.txt) |
| Repaid — flash loan to `DPPOracle` | 29,100.00 | [output.txt:322](output.txt) |
| **Net profit** | **+13,412.36** | [output.txt:340-343](output.txt) |

Attacker BUSD before: `0.01` → after: `13,412.36` ([output.txt:7-8](output.txt)). The profit is BUSD that
belonged to the pool's liquidity providers.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant D as DPPOracle (DODO)
    participant P as UN/BUSD Pair
    participant U as UN token

    A->>D: flashLoan(0, 29,100 BUSD)
    D-->>A: 29,100 BUSD

    rect rgb(227,242,253)
    Note over A,U: Step 1 — buy UN out of the pool
    A->>P: transfer 29,100 BUSD, swap(91,480.71 UN, 0)
    P->>U: transfer UN out (from == swapPair branch)
    U->>U: charge pair 7% (stake/market/contract)
    U-->>A: 85,077.06 UN (93%)
    Note over P: recorded reserve = real balance<br/>95,431.87 UN
    end

    rect rgb(255,243,224)
    Note over A,U: Steps 2-4 — transfer-in + skim loop (×3)
    loop 3 rounds
        A->>U: transfer(pair, most of my UN)
        U->>U: burn 40% of that amount from the pair
        U->>P: sync() records the lower balance
        U->>P: 90.5% of the sent UN arrives, above the reserve
        A->>P: skim(self)
        P-->>A: the same UN back, less a 7% fee
        Note over P: UN reserve falls 95K→64K→40K→21K<br/>BUSD reserve stays 59,365
    end
    end

    rect rgb(232,245,233)
    Note over A,U: Step 5 — realize profit
    A->>P: UN.transfer(pair, 54,328 UN), swap(0, 42,512 BUSD)
    P-->>A: 42,512.36 BUSD
    end

    A->>D: repay 29,100 BUSD
    Note over A: Net +13,412.36 BUSD
```

### Pool reserve evolution

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>UN 186,912.58 | BUSD 30,265.80"]
    S1["Stage 1 - After buy<br/>UN 95,431.87 | BUSD 59,365.81<br/>(+29,100 BUSD in)"]
    S2["Stage 2 - After round 1<br/>UN reserve 64,746.20 | BUSD 59,365.81<br/>31,648.67 UN burned from the pair"]
    S3["Stage 3 - After round 2<br/>UN reserve 40,136.13 | BUSD 59,365.81<br/>26,117.33 UN burned from the pair"]
    S4["Stage 4 - After round 3<br/>UN reserve 21,473.11 | BUSD 59,365.81<br/>19,906.86 UN burned from the pair"]
    S5["Stage 5 - After final sell<br/>UN reserve ~49,857 | BUSD 16,853.45<br/>(attacker pulled 42,512 BUSD)"]

    S0 -->|"buy 29,100 BUSD -> UN"| S1
    S1 -->|"transfer UN in + skim"| S2
    S2 -->|"transfer UN in + skim"| S3
    S3 -->|"transfer UN in + skim"| S4
    S4 -->|"sell UN -> BUSD"| S5

    style S2 fill:#fff3e0,stroke:#ef6c00
    style S3 fill:#fff3e0,stroke:#ef6c00
    style S4 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `UN._transfer`

```mermaid
flowchart TD
    Start(["Attacker: UN.transfer(pair, x)"]) --> Burn["_swapBurn(x)<br/>burn 40% of x from the PAIR"]
    Burn --> Sync["pair.sync()<br/>UN reserve drops, BUSD reserve unchanged"]
    Sync --> Arrive["90.5% of x arrives in the pair,<br/>above the recorded reserve"]
    Arrive --> Skim["skim(attacker)<br/>sends that UN back, less 7%"]
    Skim --> Again{"three rounds done?"}
    Again -- no --> Start
    Again -- yes --> Drain(["Sell UN at the inflated price<br/>and take 42,512 BUSD"])

    style Burn fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Sync fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Skim fill:#fff3e0,stroke:#ef6c00
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Never burn tokens from the pool in a transfer.** Remove the pair burn from `_swapBurn`. If the token should
   shrink over time, burn from the sender or from the token's own fee balance.
2. **Don't treat every transfer to the pair as a sale.** Anyone can send tokens to a pair and take them back with
   `skim()`. A token can't tell the difference at the moment of the transfer.
3. **Never call `sync()` after changing the pair's balance.** The two together let a token set its own market price.
4. **Test the loop.** A test that sends tokens to the pair, calls `skim()` and compares the pool's price before and
   after would have failed at once.

---

## Fix

**Stop burning the pair's UN and syncing its reserve on every transfer into the pair.** `_swapBurn()`,
which UN's `_transfer` runs on every transfer to `swapPair`, no longer burns `(amount * 40) / 100` UN
out of the pair's own balance. It still forwards the fee UN the token contract has collected and calls
`sync()`. Nothing else changes: no storage layout, interface or constructor change, and the
buy/sell fee branches of `_transfer` are untouched.

```diff
     function _swapBurn(uint amount) private lockTheSwap {
         if (balanceOf(address(this)) > 0)
             super._transfer(address(this), swapPair, balanceOf(address(this)));
-        if (totalCirculation() > minTotalSupply() + (amount * 40) / 100) {
-            super._burn(swapPair, (amount * 40) / 100);
-        }
+        // FIX: removed `if (...) super._burn(swapPair, (amount * 40) / 100);`: a transfer into
+        // FIX: the pair must not burn the pool's own UN and sync() the reserve down before the
+        // FIX: incoming tokens land (they would then sit above the reserve, free to skim())
         ISwapPair(swapPair).sync();
     }
```

**Why it stops the exploit.** Each `UN.transfer(pair, x)` in the attack first ran `_swapBurn(x)`:
40% of `x` was burned from the pair and `sync()` lowered `reserve0` to match, and only then did the
attacker's UN arrive, above the new reserve, where `skim()` handed it straight back. In the first
round the original code burned 31,648.67 UN and synced the reserve down to 64,746.20 UN; three rounds
took it from 95,431.88 to 21,473.11 UN while the BUSD reserve stayed at 59,365.80, and the final sell
pulled out 42,512.36 BUSD. With the fix the same transfer only adds the token's 963 UN of collected
fees and syncs (reserve 96,394.88 UN), so `skim()` returns nothing but the attacker's own UN minus
fees. After the three rounds the UN reserve is 99,145.99, the final sell asks for 20,974.11 BUSD for
UN of which only 90.5% arrives, and the pair rejects it with `Unswap: K`. The whole transaction
reverts and the pair keeps its 30,265.80 BUSD. Even a version of the loop that prices the final sell
correctly ends 9,584.09 BUSD short.

**Provenance.** MetaTrust's analysis ([tweet](https://twitter.com/MetaTrustAlert/status/1667041877428932608))
describes the transfer-to-pair + `skim()` loop and attributes it to a flaw in the UN token without
naming the code; no fix commit or patched redeploy of UN was found, so the patch is ours. The trace
pins the cause on `_swapBurn()` ([output.txt:82-93](output.txt): the transfer of 79,121.67 UN burns
31,648.67 UN from the pair, then `Sync` to 64,746.20 UN). The fees
are not involved: the buy-side branch (`from == swapPair`) does not leak extra UN from the pair. Its fee legs and the
buyer's 93% add up to exactly the swapped amount, and the pair reads its balances after the transfer,
so `reserve0` equals the pair's balance after a buy. The time-gated `burnSwapPool()` (1% of the
pair at most once every 43,000 s) is a separate, rate-limited burn the attack does not use; it is
left unchanged.

**Verified with Foundry.** The patched source ([patch/src/UN.sol](patch/src/UN.sol)) is compiled with
the on-chain contract's exact compiler settings and etched over the live `UN` at the fork block
([patch/runtime/](patch/runtime/0x1afa48b74ba7ac0c3c5a2c8b7e24eb71d440846f.hex)).
[test/UN_patch.sol](test/UN_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-06-UN_exp --match-path test/UN_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker contract ends with 13,412.34 BUSD; the pair's BUSD reserve falls from 30,265.80 to 16,853.46 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Unswap: K`; attacker 0 BUSD, the pair keeps 30,265.80 BUSD and both reserves |
| `test_patched_feeAwareLoopLosesMoney` (best case for the attacker) | PASS: with the final sell priced on the UN actually received, the loop runs to the end and loses 9,584.09 BUSD |
| `test_patched_buyAndSellStillWork` (trading still works) | PASS: a 1,000 BUSD buy delivers 93% of the output, selling it back pays 840.52 BUSD, and the sell raises the UN reserve instead of burning it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `UN`. "Go to the fix" stops on the `sync()` in `_swapBurn()` that now
books the reserve without burning the pool's UN; the walkthrough follows the attack until the final
sell reverts.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many PoCs that
fail to build under a single `forge test`):

```bash
_shared/run_poc.sh 2023-06-UN_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 28,864,173 is old). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state; most pruning public BSC RPCs
  fail at this block with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail ([output.txt:3-8](output.txt)):

```
Ran 1 test for test/UN_exp.sol:ContractTest
[PASS] testExploit() (gas: 489625)
Logs:
  Attacker BUSD balance before attack: 0.010000000000000000
  Attacker BUSD balance after attack: 13412.363310180390856151
```

---

*Reference: MetaTrust Alert — https://twitter.com/MetaTrustAlert/status/1667041877428932608 (UN, BSC, June 2023).*
