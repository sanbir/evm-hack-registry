# RFB (Roast Football) Exploit — Brute-Forceable On-Chain "Lucky Buyer" Jackpot Drain

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/input-validation/missing

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several
> unrelated PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/RFB_26f145/RFB.sol](sources/RFB_26f145/RFB.sol).

---

## Key info

| | |
|---|---|
| **Loss (this PoC)** | **+12.171906 WBNB** net profit to the attacker, captured **per single flash-loaned transaction** (≈ $3.6K at the Dec-2022 BNB price; the live attacker repeated the pattern across many txs) |
| **Vulnerable contract** | `RFB` ("Roast Football") — [`0x26f1457f067bF26881F311833391b52cA871a4b5`](https://bscscan.com/address/0x26f1457f067bF26881F311833391b52cA871a4b5#code) |
| **Drained pool / reward source** | `DividendDistributor` (the "Plazz" jackpot pool) — [`0x2BD049f1a6A4e93421D93d72AfB7Cb22Cd958c43`](https://bscscan.com/address/0x2BD049f1a6A4e93421D93d72AfB7Cb22Cd958c43) |
| **RFB/WBNB pair** | PancakeSwap V2 — [`0x03184AAA6Ad4F7BE876423D9967d1467220a544e`](https://bscscan.com/address/0x03184AAA6Ad4F7BE876423D9967d1467220a544e) |
| **Flash-loan source** | DODO `DPPAdvanced` — [`0x0fe261aeE0d1C4DFdDee4102E82Dd425999065F4`](https://bscscan.com/address/0x0fe261aeE0d1C4DFdDee4102E82Dd425999065F4) |
| **Attack tx (reference)** | [`0xcc8fdb3c6af8bb9dfd87e913b743a13bbf138a143c27e0f387037887d28e3c7a`](https://bscscan.com/tx/0xcc8fdb3c6af8bb9dfd87e913b743a13bbf138a143c27e0f387037887d28e3c7a) |
| **Chain / fork block / date** | BSC / 23,649,423 / ~Dec 5, 2022 |
| **Compiler** | RFB: Solidity v0.8.16, optimizer 200 runs · DPP: v0.6.9 |
| **Bug class** | Predictable / brute-forceable on-chain randomness funding a real-ETH reward, with no buy/sell cooldown |
| **Reference** | BlockSec — https://twitter.com/BlockSecTeam/status/1599991294947778560 |

---

## TL;DR

`RFB` is a meme token with a built-in "lucky buyer" lottery. On **every buy from the AMM pair**,
`_transferFrom` calls `luckyNum[recipient].push(randMod(recipient, amount))`
([RFB.sol:290-292](sources/RFB_26f145/RFB.sol#L290-L292)). `randMod`
([RFB.sol:413-441](sources/RFB_26f145/RFB.sol#L413-L441)) derives a "random" number from

```solidity
uint randnum = uint(keccak256(abi.encodePacked(block.number, block.timestamp, buyer, _balances[pair])));
```

and, with a 1-in-10 probability (`randnum % 10 == 8`), pays the buyer **up to 10 real ETH**
out of the external `DividendDistributor` ("Plazz") reward pool — *instantly, in the same transaction.*

Every input to that hash is either fixed within a block (`block.number`, `block.timestamp`, `buyer`)
or **fully controlled by the attacker** (`_balances[pair]` shifts deterministically with the size of
the buy). So the attacker doesn't gamble — it **searches**. It flash-loans WBNB, then loops over 50
candidate buy sizes (decrementing the input by 1 wei each time), buying-and-selling RFB each time and
keeping only the iterations where the brute-forced seed lands on the jackpot:

```solidity
for (uint256 i = 0; i < 50; i++) {
    try this.check(20 * 1e18 - i) {} catch { continue; }   // keep only profitable seeds
}
```

A single round-trip swap *loses* ≈ 2.94 WBNB to AMM + token fees, but a jackpot-winning round-trip
nets **+9 ETH − 2.94 = +6.06 WBNB**. In this PoC the search lands on the jackpot **twice**, so after
repaying the (free) DODO flash loan the attacker walks away with **12.171906 WBNB of pure profit**,
drained from the project's own reward pool.

---

## Background — what RFB does

`RFB` ([source](sources/RFB_26f145/RFB.sol)) is a standard "reflections + marketing fee" BSC meme
token (8% total fee on non-exempt transfers) with two extra gimmicks bolted onto its transfer hook:

1. **Micro-airdrop on every taxed transfer.** On any non-fee-exempt transfer, it *mints* `amount / 1e6`
   to three pseudo-random addresses derived from `keccak256(i, amount, block.timestamp)`
   ([RFB.sol:276-284](sources/RFB_26f145/RFB.sol#L276-L284)) via `_takeTransfer`, which only does
   `_balances[to] += tAmount` — i.e. it credits balances without ever debiting the sender for the
   airdropped portion. (Cosmetic for this exploit, but it is genuine unbacked inflation.)

2. **A "lucky buyer" lottery funded by an external pool.** On every *buy* (`sender == pair`),
   `randMod` rolls a number and, on a hit, calls into the `DividendDistributor` contract
   (`distributor.withdrawDistributor` / `distributor.withdrawPlazz`) which **sends ETH to the buyer**:

   ```solidity
   if      (randnum % (10000*luckyMultiplier) == 8888 && buyBNBamount > 0.1 ether) { distributor.withdrawDistributor(buyer, 79); ... } // jackpot tier
   else if (randnum % (1000 *luckyMultiplier) ==  888) { distributor.withdrawPlazz(buyer, ...×100...); } // big
   else if (randnum % (100  *luckyMultiplier) ==   88) { distributor.withdrawPlazz(buyer, ...×10... ); } // medium
   else if (randnum % (10   *luckyMultiplier) ==    8) { distributor.withdrawPlazz(buyer, ...capped 10 ether... ); } // common — 1-in-10
   ```
   ([RFB.sol:418-439](sources/RFB_26f145/RFB.sol#L418-L439))

On-chain parameters at the fork block:

| Parameter | Value |
|---|---|
| `_decimals` | 18 |
| `totalFee` | 8 (`reflection 6 + marketing 2`) |
| `sellMultiplier` | 100 |
| `luckyMultiplier` | **1** ← makes the common tier exactly a 1-in-10 hit |
| `distributor` ("Plazz" pool) | `0x2BD049f1a6A4e93421D93d72AfB7Cb22Cd958c43` |
| RFB/WBNB pair reserves (start) | **5,439,355 RFB / 29.66 WBNB** ([output.txt L58](output.txt)) |

The whole game is the bottom tier (`randnum % 10 == 8`): it fires roughly every 10th seed, and pays
**up to 10 ether** straight to the buyer. With predictable inputs, "every 10th seed" becomes "the
seed I choose."

---

## The vulnerable code

### 1. The buy hook rolls the lottery on every buy

```solidity
// RFB._transferFrom
_balances[recipient] = _balances[recipient].add(amountReceived);
emit Transfer(sender, recipient, amountReceived);

if(sender == pair){
    luckyNum[recipient].push(randMod(recipient, amount));   // ← lottery on EVERY buy
}
```
[RFB.sol:287-292](sources/RFB_26f145/RFB.sol#L287-L292)

### 2. The "randomness" is fully on-chain and attacker-steerable

```solidity
function randMod(address buyer, uint256 buyamount) internal returns(uint){
    uint randnum = uint(keccak256(abi.encodePacked(
        block.number,
        block.timestamp,
        buyer,
        _balances[pair]          // ← attacker controls this by choosing the buy size
    )));
    uint256 buyBNBamount = buyamount.div(10**_decimals).mul(getPrice());
    ...
    } else if(randnum % (10*luckyMultiplier) == 8){          // ← 1-in-10, common tier
        if(buyBNBamount > 10 ether){ buyBNBamount = 10 ether; }
        try distributor.withdrawPlazz(buyer, buyBNBamount.mul(90).div(100)){}catch {}   // pays the buyer real ETH
        try distributor.withdrawPlazz(marketingFeeReceiver, buyBNBamount.mul(10).div(100)){}catch {}
    }
    return randnum;
}
```
[RFB.sol:413-441](sources/RFB_26f145/RFB.sol#L413-L441)

There is **no commit-reveal, no VRF, no off-chain entropy, and no per-address buy cooldown**. Of the
four hashed inputs, three are constant for the whole block (`block.number`, `block.timestamp`, the
attacker's own `buyer` address) and the fourth, `_balances[pair]`, is a deterministic function of how
many RFB the attacker's buy pulls out of the pool — i.e. of the WBNB amount the attacker chooses to
spend. Decrement the input by 1 wei and `_balances[pair]` shifts by a few RFB → `randnum` changes
completely. The attacker can therefore *enumerate* seeds until one satisfies `randnum % 10 == 8`.

### 3. The reward is paid in-line, in real ETH, with no rate limit

The payout calls `distributor.withdrawPlazz(buyer, …)`, and the live trace shows the
`DividendDistributor` forwarding **9 ETH to the buyer** on a winning roll
([output.txt L?](output.txt) — `withdrawPlazz(ContractTest, 9000000000000000000)` followed by
`ContractTest::receive{value: 9000000000000000000}`). The capped tier value is `10 ether × 90% = 9 ether`.

---

## Root cause

> **A buyer-triggered, real-ETH reward is gated only by a "random" number that the buyer can compute
> and steer before sending the transaction — and the buy itself is repeatable with no cooldown.**

Concretely, four design decisions compose into a free-money loop:

1. **On-chain predictable RNG.** `keccak256(block.number, block.timestamp, buyer, _balances[pair])` is
   not random to a contract that constructs the transaction. The attacker reads the same chain state
   the contract will, so it knows the outcome *before* committing.
2. **The only attacker-variable input (`_balances[pair]`) is freely tunable.** Choosing the buy size
   is choosing the seed. The PoC's loop sweeps 50 sizes — far more than the ~10 it needs to guarantee
   one `% 10 == 8` hit.
3. **The reward pays the buyer external value (ETH), in the same transaction.** A self-referential
   "reflection" credited in the token itself could not be flash-loan-arbitraged; paying out a *third
   party's* ETH pool turns a winning roll into a withdrawal.
4. **No anti-automation guard.** No per-address/per-block cooldown, no minimum hold time, no check
   that the buyer keeps the tokens. The attacker buys, *immediately* sells back, and only the ETH
   jackpot remains — making the swap cost (≈2.94 WBNB) the entire downside and the 9-ETH jackpot the
   entire upside.

The token's own fee machinery is irrelevant to the theft: the attacker happily eats the 8% transfer
fee and the AMM fee on the throwaway round-trip, because the jackpot dwarfs it.

---

## Preconditions

- `luckyMultiplier == 1` (default), so the common tier is a true 1-in-10 — a 50-iteration sweep hits
  it with overwhelming probability.
- The `DividendDistributor` ("Plazz") pool holds ETH to pay out (it did; it forwarded 9 ETH per hit).
- Trading is live (`launchedBlock > 0`) so non-exempt buys/sells succeed. (RFB was a launched token.)
- Working capital to perform the throwaway buy/sell round-trips. Each round-trip needs ~20 WBNB but is
  recovered (minus fees) intra-transaction, so the capital is **flash-loanable** — the PoC borrows it
  from DODO's `DPPAdvanced` via a fee-free `flashLoan`
  ([DPPAdvanced.sol:1168](sources/DPPAdvanced_0fe261/DPPAdvanced.sol#L1168)).

---

## Step-by-step attack walkthrough

The PoC ([test/RFB_exp.sol](test/RFB_exp.sol)) borrows 20 WBNB from DODO, unwraps it to BNB, runs the
brute-force loop, then re-wraps and repays. All numbers below are pulled from the verbose trace
([output.txt](output.txt)); `token0 = RFB (reserve0)`, `token1 = WBNB (reserve1)`.

| # | Step | What happens on-chain | Numbers from trace |
|---|------|------------------------|--------------------|
| 0 | **Flash loan** | `DVM(dodo).flashLoan(20e18, 0, this, …)` → DODO sends 20 WBNB to attacker and calls back `DPPFlashLoanCall` | 20 WBNB borrowed (fee-free) |
| 1 | **Unwrap** | `WBNB.withdraw(20e18)` → 20 BNB on hand | |
| 2 | **Brute-force loop** | `for i in 0..50: try check(20e18 - i)` — each `check` does a buy→sell round-trip and `require`s net BNB gain; reverting (loss-making) seeds are caught & skipped | **48 of 50 reverted; 2 succeeded** |
| 2a | *Losing seed (typical)* | buy 20 BNB → ~2,012,260 RFB; sell back → ~17.056 WBNB. `randnum % 10 ≠ 8` → no jackpot. Net −2.94 BNB → `require(... > 0)` underflow-reverts, caught | e.g. `receive{value: 17056178419402791726}` and no `withdrawPlazz` |
| 2b | **Winning seed (×2)** | same buy/sell, but the chosen size makes `randnum % 10 == 8` → `distributor.withdrawPlazz(attacker, 9 ETH)` fires mid-buy. Net = 9 − 2.94 = **+6.06 BNB** → `require` passes, gains kept | `withdrawPlazz(ContractTest, 9000000000000000000)` → `receive{value: 9e18}` at the two successful `check()` iterations |
| 3 | **Re-wrap** | `WBNB.deposit{value: address(this).balance}()` → all accumulated BNB back to WBNB | `deposit{value: 32171906040749381289}` (≈32.17 WBNB) |
| 4 | **Repay loan** | `WBNB.transfer(dodo, 20e18)` | 20 WBNB returned to DODO |
| 5 | **Profit** | attacker keeps the remainder | **12.171906 WBNB** ([output.txt L6](output.txt)) |

### Inside one round-trip (`check`)

`check(amount)` ([test/RFB_exp.sol:46-53](test/RFB_exp.sol#L46-L53)):

1. record `BNBBalance = address(this).balance`
2. `BNBToRFB(amount)` — `swapExactETHForTokensSupportingFeeOnTransferTokens` (buy). The pair's
   `swap()` outputs ~2,187,239 RFB; the fee-on-transfer skims ~174,979 RFB to the RFB contract +
   3 micro-airdrops, leaving the attacker ~2,012,260 RFB. **The buy triggers `randMod` — this is where
   the 9-ETH jackpot is rolled.**
3. `RFBToBNB()` — `swapExactTokensForETHSupportingFeeOnTransferTokens` (sell). During the sell, the
   RFB contract's accumulated fee balance exceeds `swapThreshold`, so `swapBack()` fires and dumps
   100,000 RFB → ~1.48 WBNB to the fee receivers. The attacker's sell yields ~17.06 WBNB back.
4. `require(address(this).balance - BNBBalance > 0)` — succeeds **only if a jackpot fired** (otherwise
   the −2.94 BNB round-trip underflows and reverts, and the loop's `catch` moves on).

## Profit / loss accounting (WBNB)

| Item | Amount |
|---|---:|
| Round-trip swap cost per iteration (AMM + token fees) | −2.94 |
| Jackpot payout per winning iteration (`10 ETH × 90%`) | +9.00 |
| Net per winning iteration | **+6.06** |
| Winning iterations in this PoC | **2** |
| Residual / rounding across the 50-iteration sweep | ≈ +0.05 |
| WBNB balance after re-wrapping all BNB | 32.171906 |
| Less flash-loan repayment | −20.000000 |
| **Net attacker profit** | **+12.171906 WBNB** |

The profit comes entirely out of the project's `DividendDistributor` ("Plazz") ETH pool — i.e. real
money the project set aside to reward genuine buyers, redirected to an automated brute-forcer.

---

## Diagrams

### Sequence of one flash-loaned attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant D as "DODO DPP (flash loan)"
    participant R as "PancakeRouter"
    participant P as "RFB/WBNB Pair"
    participant T as "RFB token"
    participant Pl as "DividendDistributor (Plazz ETH pool)"

    A->>D: flashLoan(20 WBNB)
    D-->>A: 20 WBNB + callback DPPFlashLoanCall
    A->>A: "WBNB.withdraw(20) -> 20 BNB"

    rect rgb(255,243,224)
    Note over A,Pl: "Loop i = 0..50  (brute-force the seed)"
    loop "each candidate buy size 20e18 - i"
        A->>R: "buy: swapExactETHForTokens (amount = 20e18 - i)"
        R->>P: swap()
        P->>T: "transfer RFB to attacker (taxed)"
        T->>T: "randMod(buyer, amount): keccak(block, ts, buyer, balances[pair])"
        alt "randnum % 10 == 8  (chosen seed)"
            T->>Pl: "withdrawPlazz(attacker, 9 ETH)"
            Pl-->>A: "9 ETH"
        else "no hit"
            Note over T: "no payout"
        end
        A->>R: "sell: swapExactTokensForETH (all RFB back)"
        R->>P: swap()
        P-->>A: "~17.06 WBNB -> BNB"
        A->>A: "require(balance gain > 0)  -- reverts & is caught unless jackpot fired"
    end
    end

    A->>A: "WBNB.deposit{value: 32.17 BNB}()"
    A->>D: "WBNB.transfer(dodo, 20)  (repay)"
    Note over A: "Net +12.171906 WBNB"
```

### Why the loop works (decision flow)

```mermaid
flowchart TD
    Start(["check(amount) — one round-trip"]) --> Buy["Buy RFB with 'amount' BNB"]
    Buy --> Roll["randMod: seed = keccak(block.number, block.timestamp, buyer, balances[pair])"]
    Roll --> Q{"seed % 10 == 8 ?"}
    Q -- "no (attacker picked a losing size)" --> Sell1["Sell RFB back (~17.06 WBNB)"]
    Sell1 --> Loss["net = -2.94 BNB"]
    Loss --> Rev(["require(gain > 0) underflow-reverts<br/>-> caught by try/catch -> next i"])
    Q -- "yes (attacker steered balances[pair])" --> Pay["distributor.withdrawPlazz(attacker, 9 ETH)"]
    Pay --> Sell2["Sell RFB back (~17.06 WBNB)"]
    Sell2 --> Win["net = 9 - 2.94 = +6.06 BNB"]
    Win --> Keep(["require(gain > 0) passes<br/>-> profit retained"])

    style Pay fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Win fill:#c8e6c9,stroke:#2e7d32
    style Keep fill:#c8e6c9,stroke:#2e7d32
    style Roll fill:#fff3e0,stroke:#ef6c00
```

### Predictable RNG — why it is not random

```mermaid
flowchart LR
    subgraph Inputs["keccak256 inputs to randMod"]
        B["block.number<br/>(fixed in block)"]
        TS["block.timestamp<br/>(fixed in block)"]
        BU["buyer = attacker addr<br/>(constant)"]
        BP["balances[pair]<br/>(attacker-tunable<br/>via buy size)"]
    end
    Inputs --> H["randnum = keccak256(...)"]
    H --> M{"randnum % 10"}
    M -->|"choose buy size so == 8"| J(["9 ETH jackpot<br/>paid to attacker"])

    style BP fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style J fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **`20 * 1e18` flash-loan / buy size:** large enough that a jackpot `buyBNBamount` clamps to the
  `10 ether` cap (so the payout is the maximum 9 ETH), while keeping the throwaway swap cost (~2.94
  WBNB) far below the jackpot.
- **`20e18 - i` (i = 0..49):** the seed-search grid. Each 1-wei decrement changes how many RFB the buy
  removes from the pool, hence `_balances[pair]`, hence `randnum`. 50 candidates ≫ the ~10 needed for a
  `% 10 == 8` hit, so at least one (here two) jackpot seeds are found.
- **`try/catch … continue`:** the filter. Loss-making seeds revert on `require(gain > 0)` and are
  silently skipped; only jackpot-winning round-trips commit their state.
- **9 ETH per hit:** `min(buyBNBamount, 10 ether) × 90%` ([RFB.sol:434-437](sources/RFB_26f145/RFB.sol#L434-L437));
  the other 10% goes to `marketingFeeReceiver`.

---

## Remediation

1. **Never use on-chain data as randomness for value-bearing outcomes.** `block.number`,
   `block.timestamp`, `msg.sender`, and any same-tx-readable balance are all known to the caller. Use a
   commit-reveal scheme or a VRF (e.g. Chainlink VRF) whose output cannot be predicted when the buy is
   submitted.
2. **Decouple rewards from same-transaction buys.** Do not pay external value inside the transfer hook.
   Accrue lottery eligibility and settle it later (separate tx, or after a hold period), so a buy
   followed by an instant sell cannot extract the reward.
3. **Add anti-automation guards.** Per-address and per-block buy cooldowns, a minimum hold time before
   a buyer is reward-eligible, and excluding contracts / same-block buy-and-sell from the lottery would
   break the loop.
4. **Cap and rate-limit the reward pool drain.** Bound total payouts per block/address and require the
   buyer to *retain* the purchased tokens; a 1-in-10 payout of up to 10 ETH with no rate limit is a
   standing invitation to brute force.
5. **Remove the unbacked airdrop minting.** `_takeTransfer` credits balances without debiting anyone
   ([RFB.sol:313-321](sources/RFB_26f145/RFB.sol#L313-L321)); even though it is incidental here, it
   silently inflates supply on every taxed transfer.

---

## Fix

**Draw the lucky-buyer lottery in a later block, from the buy block's hash.** A buy from the
pair now only records a ticket (`luckyTicketBlock`, `luckyTicketBNB`: the buy block and the
buy's BNB value, computed as before). The ticket is drawn on the buyer's next buy, or by the new
`claimLucky()`, in a later block, seeded with `blockhash(ticket block)`. The payout tiers, caps
and `distributor` calls are unchanged; `luckyNum` now records the drawn numbers. Two mappings are
appended after the last state variable; no existing variable moves.

```diff
         if(sender == pair){
-            luckyNum[recipient].push(randMod(recipient,amount));
+            randMod(recipient,amount);
         }
...
-    function randMod(address buyer,uint256 buyamount) internal  returns(uint){
+    mapping (address => uint256) public luckyTicketBlock;
+    mapping (address => uint256) public luckyTicketBNB;
 
-        uint randnum = uint(keccak256(abi.encodePacked(block.number,block.timestamp,buyer,_balances[pair])));
-        uint256 buyBNBamount = buyamount.div(10**_decimals).mul(getPrice());
+    // A buy only opens a ticket for its own block. The draw happens in a later block, seeded
+    // with that block's hash, which nobody knew when the buy was sent.
+    function randMod(address buyer,uint256 buyamount) internal {
+        drawLucky(buyer);
+        luckyTicketBlock[buyer] = block.number;
+        luckyTicketBNB[buyer] = luckyTicketBNB[buyer].add(buyamount.div(10**_decimals).mul(getPrice()));
+    }
+
+    function claimLucky() external {
+        drawLucky(msg.sender);
+    }
+
+    function drawLucky(address buyer) internal {
+        uint256 ticketBlock = luckyTicketBlock[buyer];
+        if(ticketBlock == 0 || ticketBlock >= block.number) return;
+        uint256 buyBNBamount = luckyTicketBNB[buyer];
+        delete luckyTicketBlock[buyer];
+        delete luckyTicketBNB[buyer];
+        bytes32 ticketHash = blockhash(ticketBlock);
+        if(ticketHash == bytes32(0)) return; // older than 256 blocks: the ticket expired
+        uint randnum = uint(keccak256(abi.encodePacked(ticketHash,buyer)));
+        luckyNum[buyer].push(randnum);
         // increase nonce
         if(randnum%(10000*luckyMultiplier) == 8888 && buyBNBamount > (0.1 ether)){
...
             try distributor.withdrawPlazz(marketingFeeReceiver, buyBNBamount.mul(10).div(100)){}catch {}
         }
-        return randnum;
     }
```

**Why it stops the exploit.** The attack chooses its seed: each buy size gives a different
`_balances[pair]`, so the old hash, and therefore the jackpot, was known inside the
transaction, and `try/catch` threw away the losing round-trips. Now a buy pays nothing in its own
block, and its result depends on the hash of that block, which does not exist while the block is
being built. Every one of the 50 buy-then-sell round-trips just loses its swap and token fees,
so `require(gain > 0)` reverts all of them, tickets included. The exploit repays the 20 WBNB loan
with nothing left: profit 0 instead of 12.17 WBNB, and the `DividendDistributor` pool stays at
20.8588 BNB. The ticket deletes come before the `distributor` calls, so a payout that re-enters
`claimLucky()` finds no ticket.

**Provenance.** Derived. No RFB post-mortem, fix commit or patched redeploy was found; the only
analysis the PoC cites is BlockSec's X thread, which could not be retrieved here. The patch is the
smallest form of Remediation items 1-2 above (commit to the draw before its seed is known; settle
the reward in a later transaction) that needs no external oracle. Chainlink VRF would be stronger,
since a BSC validator can still bias the hash of a block it produces, but it needs a coordinator,
a subscription and constructor wiring, which a patch of the deployed contract cannot add.
`claimLucky()` is the one interface addition: without it a buyer who buys only once would never
be drawn.

**Verified with Foundry.** The patched source ([patch/src/RFB.sol](patch/src/RFB.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live `RFB` at
the fork block ([patch/runtime/](patch/runtime/0x26f1457f067bf26881f311833391b52ca871a4b5.hex)).
[test/RFB_patch.sol](test/RFB_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-12-RFB_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_jackpotBruteForced` (control, original code) | PASS: attacker keeps 12.171906 WBNB; the pool loses 17.7226 BNB net (two 9 + 1 BNB payouts, less the BNB the sells' `swapBack` adds) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: attacker profit 0 WBNB and 0 BNB; pool unchanged at 20.8588 BNB; no ticket left behind |
| `test_patched_honestBuyerTicketPaysLater` (lottery still works) | PASS: a 1 BNB buy opens a 0.9626 BNB ticket and pays nothing in its block; a same-block `claimLucky()` does nothing; in the next block a winning draw pays 0.8664 BNB (90%) to the buyer, once |
| `test_patched_losingAndExpiredTicketsPayNothing` | PASS: a losing draw and a ticket more than 256 blocks old are cleared without a payout |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `randMod()`. "Go to the fix" stops where the buy records its
ticket instead of rolling the lottery; the walkthrough follows the 50 round-trips until they all
revert and the loan is repaid with nothing left.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-12-RFB_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 23,649,423 is old). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; most public
  BSC RPCs prune it and fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()`; the brute-force loop lands on the jackpot twice and the attacker ends
  with **12.171906 WBNB**.

Expected tail:

```
Ran 1 test for test/RFB_exp.sol:ContractTest
[PASS] testExploit() (gas: 25573778)
Logs:
  [End] Attacker WBNB balance after exploit: 12.171906040749381289
```

---

*Reference: BlockSec — https://twitter.com/BlockSecTeam/status/1599991294947778560 · RFB "Roast Football", BSC, Dec 2022.*
