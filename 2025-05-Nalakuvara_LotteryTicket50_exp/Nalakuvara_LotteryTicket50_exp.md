# Nalakuvara / LotteryTicketSwap50 Exploit — Selling a Ticket Bought Tokens at 110 Times the Normal Price

> **Vulnerability classes:** vuln/defi/slippage · vuln/oracle/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [LotteryTicketSwap50.sol](sources/LotteryTicketSwap50_172119/LotteryTicketSwap50.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **105,470 USDC** profit for the attacker. The loss is with `LotteryTicketSwap50`, which paid with its liquidity: its LP tokens fell from 99.42 to 62.14 |
| **Vulnerable contract** | `LotteryTicketSwap50` — [`0x172119155a48DE766B126de95c2cb331D3A5c7C2`](https://basescan.org/address/0x172119155a48DE766B126de95c2cb331D3A5c7C2#code) |
| **Lottery ticket token** | `LotteryTicket50` (6 dec) — [`0xF9260Bb78d16286270e123642ca3DE1F2289783b`](https://basescan.org/address/0xF9260Bb78d16286270e123642ca3DE1F2289783b#code) |
| **Pool token** | `Nalakuvara` (NATA, 18 dec) — [`0xb39392F4b6D92a6BD560Ed260C2c488081aAB8E9`](https://basescan.org/address/0xb39392F4b6D92a6BD560Ed260C2c488081aAB8E9#code) |
| **Victim pool** | NATA/USDC pair (custom V2-style) — `0xaDcaaB077f636d74fd50FDa7f44ad41e20A21FEE`; router `0x09923035c264940b5db3682e8aF5D2499Ee6Eb40` |
| **Flash-loan source** | Uniswap V3 USDC pool — `0xd0b53D9277642d899DF5C87A3966A349A798F224` |
| **Attacker EOA** | [`0x3026C464d3Bd6Ef0CeD0D49e80f171b58176Ce32`](https://basescan.org/address/0x3026C464d3Bd6Ef0CeD0D49e80f171b58176Ce32) |
| **Attacker contract** | `0x1E70b608fE24C469d807fefE0c9554268ed6C1Bb` (deployed in the PoC) |
| **Attack tx** | [`0x16a99aef4fab36c84ba4616668a03a5b37caa12e2fc48923dba4e711d2094699`](https://basescan.org/tx/0x16a99aef4fab36c84ba4616668a03a5b37caa12e2fc48923dba4e711d2094699) |
| **Chain / block / date** | Base / 30,001,613 (forked at −1) / May 2025 |
| **Compiler** | Solidity v0.8.20, optimizer 999999 runs |
| **Bug class** | `transferToken()` buys NATA and adds liquidity at the current pool price without any price limit, while each ticket keeps its full fixed value |

---

## TL;DR

`LotteryTicketSwap50` sells lottery tickets for 50 USDC each. A ticket can be given back for about 49.70 USDC. In between, the contract invests the money: with one half it buys
NATA tokens, and it puts both into the NATA/USDC pool as liquidity.

It buys at **any price**. The contract accepts everything from 1 unit upwards. And if the purchase was bad, the ticket still has its full value.

1. The attacker borrows 2,930,000 USDC and buys almost all NATA in the pool with 2,800,000 USDC. Now NATA costs about **110 times** as much as before ([output.txt:80](output.txt)).
2. They buy 2,600 tickets for 130,000 USDC. The contract invests this money at the high price ([output.txt:152](output.txt), [:211](output.txt)). What it gets is worth only about 13,000 USDC at the
   normal price.
3. They sell their NATA and get **2,908,000 USDC**, 108,000 more than they paid ([output.txt:246](output.txt)). This is the money that the contract has just put into the pool.
4. They give back all tickets and get 129,220 USDC ([output.txt:408](output.txt) and following). The contract has to sell older liquidity for this.
5. They repay the loan. **105,470 USDC** is left.

So the attacker got the ticket money back **twice**: once through the pool and once for the tickets.

---

## Background — what LotteryTicketSwap50 does

| Function | What it does |
|---|---|
| `transferToken(amount)` | Takes USDC and creates tickets. Buys NATA with half of the USDC and adds NATA and USDC to the pool. The contract keeps the LP tokens |
| `DestructionOfLotteryTickets(tickets)` | Destroys tickets. Removes liquidity, sells the NATA and pays 99.4% of the ticket price |

The contract had 99.42 LP tokens before the attack. That was more than half of the pool. This money belongs to all ticket holders.

| Pool | USDC | NATA | Price of 1 million NATA |
|---|---:|---:|---:|
| Before the attack | 291,144 | 79.13 billion | 3.68 USDC |
| After the purchase of the attacker | 3,091,144 | 7.63 billion | **405.13 USDC** |

---

## The vulnerable code

### Tickets keep their value, the investment has no price limit

```solidity
function transferToken(uint amount) public returns (bool) {
    ...
    uint ticket_count = amount/MIN_DEPOSIT;
    require(coinTicket.mint(msg.sender, ticket_count * 10 ** 6), "Ticket mint failed");   // always 1 ticket for 50 USDC

    uint amountIn = amount*50/100;
    swapRouter.swapExactTokensForTokensSupportingFeeOnTransferTokens(
        amountIn,
        1,                      // ⚠️ accepts any amount of NATA, even almost nothing
        path, address(this), block.timestamp+600
    );
    ...
    (reserveUSDT, reserveNATA,) = IUniswapV2Pair(pairAddress).getReserves();              // ⚠️ price of this moment
    amountBDesired = (amountADesired * reserveNATA) / reserveUSDT;
    if(flag1){
        swapRouter.addLiquidity(
            tokenUSDT, tokenNATA, amountADesired, amountBDesired,
            1, 1,               // ⚠️ again no limit
            address(this), block.timestamp+600
        );
    }
```
([LotteryTicketSwap50.sol:903-962](sources/LotteryTicketSwap50_172119/LotteryTicketSwap50.sol#L903-L962), shortened)

### The redemption pays a fixed amount

```solidity
uint ticket_count = _amountTickets / MIN_TICKET;
uint amountUSDTALL = ticket_count * MIN_DEPOSIT;
...
coinUsdt.transfer(msg.sender, amountUSDTALL*994/1000);
```
([LotteryTicketSwap50.sol:966-1035](sources/LotteryTicketSwap50_172119/LotteryTicketSwap50.sol#L966-L1035), shortened)

---

## Root cause — why it was possible

The contract makes a promise: *a ticket is worth 49.70 USDC.* It can keep this promise only if the money for the ticket is still there. `transferToken()` risks this
money in the pool and never checks what it gets for it.

| Money for the 2,600 tickets | USDC |
|---|---:|
| Paid by the attacker | 130,000 |
| Put into the pool by the contract (purchase and liquidity) | 129,805 |
| Value of the 3.50 LP tokens that it got, at the normal price | about 12,600 |
| Promise to the attacker for the tickets | **129,220** |

The missing money is taken from the liquidity that earlier buyers have paid for.

**What isn't the main cause:** it is easy to look at the 130 redemptions, because this is where money leaves the contract. But the attacker sold their NATA **before** them. During the
redemptions the pool was almost back at its normal price (312,949 USDC and 79.13 billion NATA). Each one paid 994 USDC for tickets that had cost 1,000 USDC. Without the trick in
steps 1 to 3, the tickets alone would lose 780 USDC.

The redemption has a similar weakness, because it also uses the price of the moment. That is why the fix protects both functions.

---

## Preconditions

- The contract's investment goes to a pool with little money. Everyone can move the price there.
- Purchase, investment and redemption are possible in one transaction.
- The contract has older liquidity that can pay for the tickets.
- A flash loan. The fee was 1,750 USDC.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | Amount |
|---|---|---|---|
| 1 | Flash loan | [:51](output.txt) | 2,930,000 USDC |
| 2 | Buy NATA | [:60-80](output.txt) | 2,800,000 USDC → 71.5 billion NATA |
| 3 | Buy 2,600 tickets | [:93-108](output.txt) | 130,000 USDC |
| 3a | The contract buys NATA | [:152](output.txt) | 65,000 USDC → 157 million NATA |
| 3b | The contract adds liquidity | [:211](output.txt) | 64,805 USDC and 153 million NATA → 3.50 LP |
| 4 | Sell the NATA | [:225-246](output.txt) | 71.5 billion NATA → **2,908,000 USDC** |
| 5 | Give back 20 tickets, 130 times | [:260-408](output.txt) and following | 130 × 994 = 129,220 USDC |
| 6 | Repay the loan | [:19767](output.txt) | 2,931,750 USDC |
| 7 | Send the profit to the attacker | [:19779](output.txt) | **105,470 USDC** |

In step 3a, 65,000 USDC would normally have bought about **14 billion** NATA. At the price of the attacker, the contract got **0.157 billion**.

### One of the 130 redemptions

1. The attacker destroys 20 tickets.
2. The contract removes 0.277 LP and gets 498.17 USDC and 126 million NATA ([output.txt:317](output.txt)).
3. It sells the NATA for 495.50 USDC ([output.txt:378](output.txt)).
4. It pays 994 USDC ([output.txt:408](output.txt)).

### Profit accounting (USDC, attacker contract)

| Item | USDC |
|---|---:|
| Purchase of NATA | −2,800,000 |
| Sale of NATA | +2,908,000 |
| *Won through the pool* | *+108,000* |
| Tickets bought | −130,000 |
| Tickets given back | +129,220 |
| Fee of the flash loan | −1,750 |
| **Profit** | **105,470** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant P as NATA/USDC pool
    participant L as LotteryTicketSwap50

    A->>P: buy NATA for 2,800,000 USDC
    Note over P: NATA costs 110 times as much
    A->>L: buy 2,600 tickets for 130,000 USDC
    L->>P: buy NATA for 65,000 USDC
    L->>P: add 64,805 USDC and NATA
    P-->>L: LP tokens, worth about 12,600 USDC
    A->>P: sell all NATA
    P-->>A: 2,908,000 USDC
    Note over P: normal price again
    loop 130 times
        A->>L: give back 20 tickets
        L->>P: remove liquidity, sell NATA
        L-->>A: 994 USDC
    end
    Note over A: + 105,470 USDC
```

### Where the 130,000 USDC went

```mermaid
flowchart TD
    T["130,000 USDC for tickets"] --> C["The contract invests it<br/>at 110 times the normal price"]
    C --> P["The pool has the USDC"]
    P --> A1(["Attacker sells NATA:<br/>+ 108,000 USDC"])
    T --> K["2,600 tickets,<br/>still worth 129,220 USDC"]
    K --> O["Older liquidity of the contract pays"]
    O --> A2(["Attacker gives the tickets back:<br/>+ 129,220 USDC"])
    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style A1 fill:#fff3e0,stroke:#ef6c00
    style A2 fill:#fff3e0,stroke:#ef6c00
```

---

## Remediation

1. **Never trade at a price that a stranger can set in the same transaction.** The fix below refuses to work if the pool has already traded in this block.
2. **Set a real minimum amount** for each trade and each liquidity deposit. It must come from a price that can't be moved for a moment, such as an average over time.
3. **Tie the ticket value to the money behind it.** If the investment loses value, a fixed promise can't be kept.
4. **Keep USDC for the redemptions** instead of investing everything in a volatile token.

---

## Fix

**Refuse ticket deposits and redemptions once the pair has traded in the same block.**
`transferToken()` and `DestructionOfLotteryTickets()` get a `poolNotTradedThisBlock` modifier
that reads the NATA/USDC pair's `blockTimestampLast` and reverts when it equals
`block.timestamp`. The modifier is declared at the end of the contract, so the two function
bodies keep their line numbers. Nothing else changes: no storage, constructor or interface change.

```diff
-    function transferToken(uint  amount) public returns (bool) {
+    function transferToken(uint  amount) public poolNotTradedThisBlock returns (bool) {
         IUniswapV2Router02  swapRouter = IUniswapV2Router02(ROUTER_ADDRESS);
@@
-    function DestructionOfLotteryTickets(uint  _amountTickets) public returns(bool){
+    function DestructionOfLotteryTickets(uint  _amountTickets) public poolNotTradedThisBlock returns(bool){
         IUniswapV2Router02  swapRouter = IUniswapV2Router02(ROUTER_ADDRESS);
@@
         IERC20(coinAddr).transfer(msg.sender,amount);
     }
 
+    // FIX: both functions swap and add/remove liquidity at the pair's spot price with no
+    // slippage bound (min amounts = 1). Refuse to run once the pair has already traded in
+    // this block, so a same-transaction (flash-loan) price manipulation cannot set that price.
+    modifier poolNotTradedThisBlock() {
+        (,, uint32 lastTrade) = IUniswapV2Pair(pairAddress).getReserves();
+        require(lastTrade != uint32(block.timestamp), "Pair already traded in this block");
+        _;
+    }
+
 }
```

**Why it stops the exploit.** The attacker's gain is made around `transferToken()`. After the
2,800,000 USDC swap the pair prices NATA about 110 times higher than at the start of the block,
and `transferToken(130,000 USDC)` then sells 65,000 USDC for NATA and adds 64,805 USDC of
liquidity at that price, with minimum amounts of 1. Selling the 71.5e27 NATA back returns
2,908,000 USDC, 108,000 more than the attacker paid; the 130 redemptions only turn the 2,600
tickets back into 129,220 USDC at the fixed ticket value, paid out of the contract's pooled LP.
With the fix, the attacker's own swap has just set the pair's `blockTimestampLast` to the current
block, so `transferToken()` reverts with `Pair already traded in this block`. The revert unwinds
the flash loan: the attacker ends with 0 USDC, no tickets are minted, and `LotteryTicketSwap50`
keeps all 99.4156 of its LP tokens (the original code loses 37.2714 of them). An honest deposit
or redemption only has to land in a block where the pair has not traded yet; a second one in the
same block waits one block. The guard does not replace a real price oracle: it removes the
atomic, flash-loan form of the attack, and a manipulation that has to hold the price across a
block boundary needs the attacker's own capital and is open to arbitrage.

**Provenance.** TenArmor's analysis ([alert](https://x.com/TenArmorAlert/status/1921046572353417560))
names the root cause: the fixed value of a lottery ticket and the missing slippage protection
when `transferToken()` swaps and adds liquidity, after a flash-loan move of the NATA price. No
fixed redeploy, fix commit or post-mortem from the project was found, so the code fix is ours.
The system has no price oracle, and a TWAP check would need stored price observations that do
not exist on chain, so the patch guards the price the trades run at (the price the block
started with) instead. `DestructionOfLotteryTickets()` gets the same guard because it also sizes
its LP removal and its NATA sale from the live reserves. `flag1`
is `true` at the fork block. The trace shows `transferToken()` calling `addLiquidity`
(64,805 USDC + 1.53e26 NATA), and that liquidity, added at the skewed price, is part of what the
attacker's sell-back recovers.

**Verified with Foundry.** The patched source ([patch/src/LotteryTicketSwap50.sol](patch/src/LotteryTicketSwap50.sol))
is compiled with the on-chain contract's exact compiler settings and etched over the live
`LotteryTicketSwap50` at the fork block
([patch/runtime/](patch/runtime/0x172119155a48de766b126de95c2cb331d3a5c7c2.hex)).
[test/Nalakuvara_LotteryTicket50_patch.sol](test/Nalakuvara_LotteryTicket50_patch.sol) runs the
same attack against both versions (deployed with CREATE2, because the fork state already has code
at the attacker's CREATE address):

```bash
_shared/run_poc.sh 2025-05-Nalakuvara_LotteryTicket50_exp --match-path test/Nalakuvara_LotteryTicket50_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_attackProfits105470Usdc` (control, original code) | PASS: attacker ends with 105,470 USDC; `LotteryTicketSwap50` LP 99.4156 → 62.1442 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pair already traded in this block`; attacker 0 USDC; LP, contract USDC, pair reserves and ticket supply unchanged |
| `test_patched_depositAndRedeemStillWork` (functionality) | PASS: a 100 USDC deposit mints 2 tickets and adds liquidity; a second deposit in the same block reverts and succeeds one block later; redeeming the 2 tickets pays 99.4 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" jumps to the new check in the modifier,
where `transferToken()` stops the attack.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many unrelated
PoCs that fail to whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2025-05-Nalakuvara_LotteryTicket50_exp -vvvvv
```

- RPC: a **Base archive** endpoint is required (fork block 30,001,612). `foundry.toml` uses
  `https://base.publicnode.com`, which serves historical state at that block; the default Infura key
  prunes it (`pruned history unavailable`) and `base.drpc.org` rate-limits (HTTP 429) mid-trace.
- Result: `[PASS] testExploit()` with `USDC after attack: 105470.000000`.

Expected tail:

```
Ran 1 test for test/Nalakuvara_LotteryTicket50_exp.sol:Nalakuvara_LotteryTicket50_exp
[PASS] testExploit() (gas: 20689316)
  USDC before attack: 0.000000
  USDC after attack: 105470.000000
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: TenArmor — https://x.com/TenArmorAlert/status/1921046572353417560 ; SlowMist Hacked — https://hacked.slowmist.io/ (Nalakuvara / LotteryTicket50, Base, ~$105.47K).*
