# LaEeb Exploit — Any Seller Can Trigger a 4 BNB Buy-Back With No Minimum Output, Then Sell Into It

> **Vulnerability classes:** vuln/defi/slippage · vuln/defi/sandwich-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not compile under a single `forge build`, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [LaEeb.sol](sources/LaEeb_a2B8A1/LaEeb.sol);
> victim AMM pair: [PancakePair.sol](sources/PancakePair_3921E8/PancakePair.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~1.81 WBNB** (≈ $370 at the time). The money came from 4 BNB that the LaEeb token contract held for buy-backs |
| **Vulnerable contract** | `LaEeb` — [`0xa2B8A15A07385EA933088c6bcBB38B84c1051a58`](https://bscscan.com/address/0xa2B8A15A07385EA933088c6bcBB38B84c1051a58#code) |
| **Pool used** | LaEeb/WBNB PancakeSwap V2 pair — [`0x3921E8cb14e2C08DB989FDF88D01220a0C53cC91`](https://bscscan.com/address/0x3921E8cb14e2C08DB989FDF88D01220a0C53cC91) |
| **Attacker EOA** | [`0x7cb74265e3e2d2b707122bf45aea66137c6c8891`](https://bscscan.com/address/0x7cb74265e3e2d2b707122bf45aea66137c6c8891) |
| **Attacker contract** | [`0x9180981034364f683ea25bcce0cff5e03a595bef`](https://bscscan.com/address/0x9180981034364f683ea25bcce0cff5e03a595bef) |
| **Attack tx** | [`0x0d13a61e9dc81cfae324d3d80e49830d9bbae300f760e016a15600889a896a1b`](https://app.blocksec.com/explorer/tx/bsc/0x0d13a61e9dc81cfae324d3d80e49830d9bbae300f760e016a15600889a896a1b) |
| **Flash-loan source** | DODO DPP pool — `0x6098A5638d8D7e9Ed2f952d35B2b67c34EC6B476` (8.6 WBNB) |
| **Chain / block / date** | BSC / fork **33,053,187** / **2023-10-30** |
| **Compiler** | LaEeb: Solidity v0.8.7, optimizer 1 run; Pair: v0.5.16 |
| **Bug class** | The token spends its own BNB on a buy-back inside `_transfer`, with a minimum output of 0, at a moment any seller can choose |

---

## TL;DR

The LaEeb token kept BNB to buy back and destroy its own tokens. It did this automatically in the middle of someone's sale, for exactly 4 BNB, and accepted any price. The attacker bought first to push the price up, made the token buy at the high price, and sold right after it. The 4 BNB raised the price the attacker sold at, which left them with 1.81 WBNB.

This is a sandwich attack: buy before a large order you can predict, and sell after it. Here the attacker also decided
when the large order ran.

1. The attacker borrows 8.6 WBNB in a free flash loan and buys about 7.2e31 LaEeb. This raises the price.
2. The buy-back only runs when the token contract holds at least 4 BNB. It holds 3.57. The attacker sends LaEeb to the
   pair and takes it back with `skim()`, ten times. Each round generates fees, and the token sells those fees for BNB.
   Its balance rises just above 4 BNB.
3. The attacker sells everything. **Before** the sale is carried out, LaEeb's `_transfer` spends
   [4 BNB on the buy-back](sources/LaEeb_a2B8A1/LaEeb.sol#L1070-L1072) with `amountOutMin = 0`
   ([output.txt:6385](output.txt)). The pair's WBNB goes from 16.56 to 20.56.
4. The attacker's sale then goes through at the higher price and returns **10.41 WBNB**
   ([output.txt:6817](output.txt)). They repay 8.6 and keep **1.81 WBNB**.

Without the buy-back, the same steps return about 7.50 WBNB, less than the loan.

---

## Background — what LaEeb does

`LaEeb` ([source](sources/LaEeb_a2B8A1/LaEeb.sol)) is a BEP-20 "SafeMoon-style" token with a
210 trillion supply and an elaborate fee/dividend system layered on top of a standard
OpenZeppelin ERC20:

- **Per-AMM-transfer fees.** When a transfer touches the PancakeSwap pair (a registered
  `automatedMarketMakerPairs`), `_transfer()` slices the amount into six fee buckets —
  marketing (`marketingFee = 100` bps), liquidity (`liquidityFee = 50`), LP (`lpFee = 100`),
  liquidity-dead (`liquidityDeadFee = 50`), referral (`commFee = 100`), plus a dead bucket —
  and moves those tokens into the token contract / referral chain
  ([LaEeb.sol:1091-1142](sources/LaEeb_a2B8A1/LaEeb.sol#L1091-L1142)).
- **Automatic buy-back.** `AmountDeadBNB = 4 BNB`. When the contract holds that much, it buys LaEeb with it and sends
  the tokens to a dead wallet, which takes them out of circulation
  ([LaEeb.sol:1070-1072](sources/LaEeb_a2B8A1/LaEeb.sol#L1070-L1072)).
- **Automatic fee sales.** On any qualifying transfer where the contract has
  accumulated enough fee tokens, `_transfer()` flips the `swapping` guard and calls a battery
  of internal routines — `swapAndLiquify`, `swapTokensForEthXH`, `swapAndSendDividends`,
  `swapTokensForEthYX` — each of which **sells LaEeb back through the PancakeSwap router for
  BNB / CAKE** ([LaEeb.sol:1060-1086](sources/LaEeb_a2B8A1/LaEeb.sol#L1060-L1086);
  swap helpers at [:1161-1245](sources/LaEeb_a2B8A1/LaEeb.sol#L1161-L1245)).
- **Dividend tracker.** After every transfer it pokes an external `dividendTracker.process()`
  loop ([LaEeb.sol:1145-1157](sources/LaEeb_a2B8A1/LaEeb.sol#L1145-L1157)).

The victim AMM is a stock PancakeSwap V2 pair
([PancakePair.sol:304](sources/PancakePair_3921E8/PancakePair.sol#L304)). Two of its
functions matter here:

- **`skim(to)`** — sends any token balance above the recorded reserve to `to`. Anyone may call it
  ([PancakePair.sol:483-488](sources/PancakePair_3921E8/PancakePair.sol#L483-L488)). Here it returns the LaEeb the
  attacker sends in, so they can generate fees without giving up their tokens.
- **`swap(...)`** — the normal trade function. The price comes from the two reserves.

On-chain state at the fork block (read from the trace's `getReserves` / `balanceOf` returns):

| Parameter | Value |
|---|---|
| `token0` (reserve0) | **LaEeb** |
| `token1` (reserve1) | **WBNB** |
| `reserve0` (LaEeb) | 150,941,689,913,701,737,074,332,774,368,886 (≈ 1.509e32) |
| `reserve1` (WBNB) | 8.672 WBNB |
| BNB held by the LaEeb contract | **3.57 BNB** |
| `AmountCountDeadBNB` (total BNB set aside for buy-backs) | 78.56 BNB; it is never reduced, so it doesn't limit anything |

---

## The vulnerable code

### 1. A buy-back inside `_transfer` (the bug)

```solidity
if( canSwap &&
    !swapping &&
    automatedMarketMakerPairs[to] &&        // any transfer TO the pair, so any sale
    from != owner() && to != owner() &&
    bbswapAndLiquifyEnabled &&
    from != address(this)
) {
    swapping = true;
    if(address(this).balance >= AmountDeadBNB && AmountCountDeadBNB >= AmountDeadBNB){
         swapETHForTokensToAddress(AmountDeadBNB, deadWallet);   // ⚠️ spends 4 BNB right now
    }
    // ... four fee sales ...
    swapping = false;
}
// ... only after this do the seller's tokens reach the pair
```
([LaEeb.sol:1060-1086](sources/LaEeb_a2B8A1/LaEeb.sol#L1060-L1086))

The order matters. The seller calls the router, and the router moves the seller's LaEeb to the pair. That move enters
`_transfer`, which runs the buy-back first. So the token always buys **immediately before** the seller sells.

### 2. The buy-back accepts any price

```solidity
function swapETHForTokensToAddress(uint256 ethAmount,address to) private {
    address[] memory path = new address[](2);
    path[0] = uniswapV2Router.WETH();
    path[1] = address(this);
    // make the swap
    uniswapV2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value:ethAmount}(
        0,                                  // ⚠️ minimum output: any amount is fine
        path,
        to,
        block.timestamp
    );
}
```
([LaEeb.sol:1205-1217](sources/LaEeb_a2B8A1/LaEeb.sol#L1205-L1217))

The minimum output protects a trader from a manipulated price. With 0, the token buys however expensive the attacker
has made LaEeb.

### 3. The attacker can fund the last bit of the buy-back

`swapAndLiquify`, `swapTokensForEthXH` and `swapTokensForEthYX` sell the collected fees for BNB, and that BNB stays in
or passes through the token contract. The contract was 0.43 BNB short of the 4 BNB threshold. Ten rounds of
`transfer` to the pair followed by `skim()` produced enough fees to close the gap.

These fee sales are not where the profit comes from. They sell LaEeb, which pushes its price **down**, against the
attacker. The attacker accepts that cost to unlock the 4 BNB.

---

## Root cause — why it was possible

**The token made a large, predictable purchase at a time chosen by the person trading against it.** Three choices
combine:

1. **The trigger is public.** Any transfer to the pair starts the buy-back once the contract holds 4 BNB.
2. **The size is fixed and large for this pool.** The pair held 8.67 WBNB before the attack. A 4 BNB order moves such a
   pool a lot.
3. **There is no price limit.** `amountOutMin` is 0.

The pair's WBNB reserve in the trace shows where the money comes from:

| Moment | Pair's WBNB | Source |
|---|---:|---|
| Before the attack | 8.67 | |
| After the attacker buys with 8.6 WBNB | 17.27 | [output.txt:200](output.txt) |
| After ten rounds of fee sales | 16.56 | [output.txt:6270](output.txt) |
| **After the token's 4 BNB buy-back** | **20.56** | [output.txt:6426](output.txt) |
| After the attacker sells | 10.10 | [output.txt:6816](output.txt) |

The pair ends with **more** WBNB than it had at the start. The loss is in the token contract, which paid 4 BNB for
tokens at an inflated price: its balance falls from 3.57 BNB to 0.03.

---

## Preconditions

- LaEeb's `bbswapAndLiquifyEnabled == true` (default), so a transfer to the pair can start the buy-back.
- The LaEeb contract holds 4 BNB or close to it. It held 3.57, near enough for the attacker to fill the gap.
- A funding source for the initial LaEeb buy. Here an **8.6 WBNB DODO (DPP) flash loan**
  ([test/LaEeb_exp.sol:26](test/LaEeb_exp.sol#L26)) — fully repaid intra-transaction, so the
  attack is effectively capital-free.
- `skim()` is open to anyone, as in all standard Uniswap V2 pairs. It makes the ten rounds cheap.

---

## Attack walkthrough (with on-chain numbers from the trace)

`token0 = LaEeb` (`reserve0`), `token1 = WBNB` (`reserve1`). All figures are taken directly
from the `Swap` / `Sync` events and `balanceOf` returns in [output.txt](output.txt).

| # | Step | LaEeb action | WBNB effect | Source |
|---|------|--------------|-------------|--------|
| 0 | **Flash loan** | DODO DPP lends 8.6 WBNB to the attacker | attacker WBNB: 0 → 8.6 | [output.txt:19-22](output.txt) |
| 1 | **Buy LaEeb** — `swapExactTokensForTokensSupportingFeeOnTransferTokens(8.6 WBNB → LaEeb)` | attacker receives ≈ 7.205e31 LaEeb (after FoT fee); `reserve1` re-synced to **17.27 WBNB** | pool WBNB reserve now 17.27 | [output.txt:200-211](output.txt) |
| 2 | **Transfer and skim, ×10** — `LaEeb.transfer(pair, 3.255e30)`, then `pair.skim(attacker)` | each transfer pays fees, which the token sells to the pair for BNB; `skim()` returns the attacker's LaEeb | pool WBNB falls from 17.27 to 16.56; the token's own BNB rises above 4 | first fee sale [output.txt:251](output.txt), last skim [output.txt:6327](output.txt) |
| 3 | **Start the final sale** of 6.95e31 LaEeb | the router moves the LaEeb to the pair, which enters `_transfer` | — | [output.txt:6381](output.txt) |
| 3a | **The token buys back** with 4 BNB and `amountOutMin = 0`, before the sale | 1.551e31 LaEeb goes to the dead wallet | pool WBNB 16.56 → **20.56** | [output.txt:6385-6427](output.txt) |
| 3b | **The sale completes** (6.672e31 LaEeb reaches the pair after fees) | attacker has sold everything | attacker receives **10.41 WBNB** | [output.txt:6817](output.txt) |
| 4 | **Repay** — `WBNB.transfer(DPP, 8.6)` | — | attacker WBNB: 10.41 → **1.81** | [output.txt:6824](output.txt) |

**Result:** attacker ends with **1.810006799591890007 WBNB** (`[End] Attacker WBNB after
exploit`), paid for by the token's 4 BNB buy-back.

### What the ten rounds are for

They only bring the token contract's BNB from 3.57 to just over 4. Each round costs the attacker transfer fees and
lowers the LaEeb price a little. Without the buy-back, this attack loses money: the same steps on the patched token
return about 7.50 WBNB for the 8.6 spent.

### Profit accounting (WBNB)

| Direction | Amount |
|---|---:|
| Borrowed (DODO flash loan) | 8.6 |
| Spent — initial LaEeb buy | 8.6 |
| Received — final LaEeb sale | 10.41 |
| Repaid — flash loan | 8.6 |
| **Net profit** | **+1.81** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant D as "DODO DPP pool"
    participant R as "PancakeRouter"
    participant P as "LaEeb/WBNB Pair"
    participant T as "LaEeb token"

    Note over P: "Initial: reserve0 1.509e32 LaEeb / reserve1 8.672 WBNB"
    Note over T: "holds 3.57 BNB for buy-backs"

    D->>A: "flashLoan 8.6 WBNB"

    rect rgb(255,243,224)
    Note over A,T: "Step 1 — buy a huge LaEeb bag"
    A->>R: "swap 8.6 WBNB -> LaEeb"
    R->>P: "swap()"
    P-->>A: "~7.205e31 LaEeb (after FoT)"
    Note over P: "17.27 WBNB, LaEeb price is up"
    end

    rect rgb(255,235,238)
    Note over A,T: "Step 2 — generate fees (x10)"
    loop "10 rounds"
        A->>T: "transfer 3.255e30 LaEeb -> Pair"
        T->>R: "swapExactTokensForETH (sell fee LaEeb)"
        R-->>T: "BNB"
        A->>P: "skim(attacker)"
        P-->>A: "LaEeb returned"
    end
    Note over T: "now holds just over 4 BNB"
    end

    rect rgb(227,242,253)
    Note over A,T: "Step 3 — sell, with a buy-back in the middle"
    A->>R: "swap all LaEeb -> WBNB"
    R->>T: "move the LaEeb to the pair"
    T->>P: "first: buy LaEeb with 4 BNB, minimum output 0"
    Note over P: "WBNB 16.56 -> 20.56"
    T->>P: "then: the attacker's LaEeb arrives"
    R->>P: "swap()"
    P-->>A: "10.41 WBNB"
    end

    rect rgb(232,245,233)
    Note over A,T: "Step 4 — repay"
    A->>D: "transfer 8.6 WBNB (repay loan)"
    end

    Note over A: "Net +1.81 WBNB (from the token's 4 BNB)"
```

### Pool / attacker state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>reserve0 1.509e32 LaEeb | reserve1 8.672 WBNB<br/>token contract holds 3.57 BNB"]
    S1["Stage 1 - After buy<br/>attacker holds ~7.205e31 LaEeb<br/>pair holds 17.27 WBNB"]
    S2["Stage 2 - After 10x transfer+skim<br/>pair holds 16.56 WBNB<br/>token contract holds just over 4 BNB"]
    SB["Stage 2b - Token buys back<br/>4 BNB spent, minimum output 0<br/>pair holds 20.56 WBNB"]
    S3["Stage 3 - After final dump<br/>attacker receives 10.41 WBNB<br/>pair holds 10.10 WBNB"]
    S4["Stage 4 - After repay<br/>attacker keeps 1.81 WBNB"]

    S0 -->|"swap 8.6 WBNB -> LaEeb"| S1
    S1 -->|"transfer(pair)+skim(self) x10"| S2
    S2 -->|"attacker starts to sell"| SB
    SB -->|"attacker's sale completes"| S3
    S3 -->|"repay 8.6 WBNB to DODO"| S4

    style S2 fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style SB fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S4 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `_transfer`

```mermaid
flowchart TD
    Start(["Someone sells LaEeb:<br/>_transfer(seller, pair, amount)"]) --> Bal{"token contract holds<br/>at least 4 BNB?"}
    Bal -- "no" --> Fees["sell collected fees for BNB"]
    Bal -- "yes" --> Buy["⚠️ buy LaEeb with 4 BNB<br/>amountOutMin = 0"]
    Buy --> Up["the pair's price goes up"]
    Up --> Fees
    Fees --> Move["the seller's LaEeb reaches the pair"]
    Move --> Sell(["the seller sells at the new price"])

    style Buy fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Up fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **8.6 WBNB flash loan:** about as much as the pair's own 8.67 WBNB, so the first purchase roughly quadruples the
  price before the buy-back.
- **4 BNB (`AmountDeadBNB`):** set by the token. It is the fixed size of each buy-back and the amount at stake.
- **`3,255,594,269,218 ether` per transfer (≈ 3.255e30 LaEeb), 10 times:** enough fees to lift the token contract from
  3.57 BNB to just over 4.
- **Final sale of all LaEeb (~6.95e31):** triggers the buy-back and sells right after it.

---

## Remediation

1. **Don't trade inside `_transfer`.** Run buy-backs from a separate function that a trusted keeper calls.
2. **Always set a minimum output.** The keeper should calculate it off-chain. A price read from the same pool in the
   same transaction doesn't help, because the attacker has already moved it.
3. **Make buy-backs small and irregular.** A 4 BNB order in a pool with under 9 WBNB is worth attacking even without a
   public trigger.
4. **Keep the counters correct.** `AmountCountDeadBNB` should go down when BNB is spent. It never did, so it could not
   limit the buy-backs.

---

## Fix

**Take the BNB buy-back out of the transfer path.** `_transfer()` no longer spends 4 BNB of the
token's own balance buying LaEeb for the dead wallet whenever a transfer goes to the pair. The
buy-back becomes `buyBackAndBurn(amountOutMin)`, callable only by `newmarket` (the contract's
existing `executeDo` admin), with a caller-set minimum output, and it now subtracts the BNB it
spends from `AmountCountDeadBNB`. The fee auto-sells are unchanged. The storage layout is
unchanged; the only interface change is the new function.

```diff
             swapping = true;
-            if(address(this).balance >= AmountDeadBNB && AmountCountDeadBNB >= AmountDeadBNB){
-                 swapETHForTokensToAddress(AmountDeadBNB,deadWallet);  
-            }
+            // The BNB buy-back-and-burn no longer runs inside a transfer: a seller could pump
+            // the price, trigger the buy-back with its own sell and dump into it.
+            // newmarket runs it with buyBackAndBurn() and a minimum output instead.
             if(AmountLiquidityFee >= (30000 * (10**18))  &&  balanceOf(address(this)) >= AmountLiquidityFee ){
                  swapAndLiquify(AmountLiquidityFee);  
              }
@@
-    function swapETHForTokensToAddress(uint256 ethAmount,address to) private {
+    function swapETHForTokensToAddress(uint256 ethAmount,address to,uint256 amountOutMin) private {
         address[] memory path = new address[](2);
         path[0] = uniswapV2Router.WETH();
         path[1] = address(this);
         // make the swap
         uniswapV2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value:ethAmount}(
-            0,
+            amountOutMin,
             path,
             to,
             block.timestamp
@@
+    function buyBackAndBurn(uint256 amountOutMin) public executeDo {
+        require(address(this).balance >= AmountDeadBNB && AmountCountDeadBNB >= AmountDeadBNB, "nothing to buy back");
+        AmountCountDeadBNB = AmountCountDeadBNB.sub(AmountDeadBNB);
+        swapping = true;
+        swapETHForTokensToAddress(AmountDeadBNB,deadWallet,amountOutMin);
+        swapping = false;
+    }
```

**Why it stops the exploit.** The value the attacker takes comes from this buy-back, not from
the fee auto-sells (those sell LaEeb into the pair and push its price down). At the fork block
the token held 3.57 BNB and `AmountCountDeadBNB` was already 78.56 BNB (it is never
decremented), so only the balance check stood between any seller and a 4 BNB buy-back. The ten
transfer-and-skim rounds make the fee swaps lift the token's BNB just over 4. The final sell
then enters the swap engine, which first spends 4 BNB buying LaEeb for the dead wallet with no
minimum output (the pair's WBNB reserve goes from 16.56 to 20.56) and only then lets the
attacker's 6.95e31 LaEeb reach the pair: the dump returns 10.41 WBNB, 8.6 repay the loan and
1.81 stay. On the patched token no buy-back runs inside the sell. The same steps return about
7.50 WBNB, the 8.6 WBNB repayment fails, and the whole transaction reverts; the pool and the
token's BNB are untouched.

**Provenance.** Derived. No post-mortem, fix commit or redeploy of LaEeb was found: the token's
owner is renounced, the only analysis is the MetaSec note referenced below, and
[DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/past/2023/README.md#20231030-laeeb---lack-slippage-protection)
lists the incident as "Lack Slippage Protection". A minimum output alone cannot be set safely
inside a transfer (any on-chain reference price is the one the attacker just moved), so the fix
moves the buy-back to the trusted `newmarket` admin, who passes the minimum output. The trace
(the `Swap` with `amount1In` 4 BNB to the dead wallet during the final sell) shows the 4 BNB
buy-back at [LaEeb.sol:1070-1072](sources/LaEeb_a2B8A1/LaEeb.sol#L1070-L1072) is what the
attack harvests.

**Verified with Foundry.** The patched source ([patch/src/LaEeb.sol](patch/src/LaEeb.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live `LaEeb`
at the fork block ([patch/runtime/](patch/runtime/0xa2b8a15a07385ea933088c6bcbb38b84c1051a58.hex));
the tests are in [test/LaEeb_patch.sol](test/LaEeb_patch.sol).

```bash
_shared/run_poc.sh 2023-10-LaEeb_exp --match-path test/LaEeb_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_buybackSandwichProfits` (control, original code) | PASS: the token's BNB goes from 3.57 to 0.03, the dump returns 10.41 WBNB, the attacker keeps 1.810006799591890007 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts repaying the loan; attacker 0 WBNB, pool WBNB and token BNB unchanged; without the loan wrapper the same steps return 7.50 WBNB for 8.6 and the token keeps 4.02 BNB |
| `test_patched_buyAndSellStillWork` (functionality) | PASS: with 4.57 BNB in the token, a 1 WBNB buy and sell returns 0.92 WBNB, fees are still auto-sold, no BNB is spent and nothing goes to the dead wallet |
| `test_patched_buyBackAndBurnIsAdminOnly` (functionality) | PASS: other callers revert with `failed`; `newmarket` buys back exactly 4 BNB of LaEeb for the dead wallet and `AmountCountDeadBNB` drops by 4; an unreachable minimum output reverts |

The folder's `test/2023-10-LaEeb.sol` is the Playground's cheatcode-free copy of the exploit (it
has no fork set-up) and fails under `forge test` with or without the patch.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops in LaEeb's swap engine during the
attacker's final sell, where the buy-back used to run.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has
many unrelated PoCs that fail to compile under a single `forge build`):

```bash
_shared/run_poc.sh 2023-10-LaEeb_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 33,053,187 is old; most public BSC
  RPCs prune it and fail with `header not found` / `missing trie node`).
  `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which serves historical state
  at that block.
- Result: `[PASS] testExploit()`; the attacker's WBNB goes from 0 to **1.810006799591890007**.

Expected tail:

```
[PASS] testExploit() (gas: 12807335)
  [Begin] Attacker WBNB before exploit: 0.000000000000000000
  [End] Attacker WBNB after exploit: 1.810006799591890007

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: PoC TX (BlockSec) https://app.blocksec.com/explorer/tx/bsc/0x0d13a61e9dc81cfae324d3d80e49830d9bbae300f760e016a15600889a896a1b — analyst note by @MetaSec_xyz (https://x.com/MetaSec_xyz/status/1718964562165420076). LaEeb, BSC, ~1.8 WBNB.*
