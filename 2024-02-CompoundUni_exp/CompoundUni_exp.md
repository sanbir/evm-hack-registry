# Compound v2 UNI Incident — The Safety Check of the Oracle Rejected the Correct Price, So the Old One Stayed

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/logic/wrong-condition · vuln/oracle/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_Uniswap_UniswapAnchoredView.sol](sources/UniswapAnchoredView_50ce56/contracts_Uniswap_UniswapAnchoredView.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About **$439,537** of bad debt in the UNI market of Compound v2 (public reports). This reproduction shows one transaction with a profit of **1,273.31 USDC** |
| **Vulnerable contract** | Compound v2 Open Oracle `UniswapAnchoredView` — [`0x50ce56A3239671Ab62f185704Caedf626352741e`](https://etherscan.io/address/0x50ce56A3239671Ab62f185704Caedf626352741e#code) |
| **Victim pool / protocol** | Compound v2 cUNI market — `cUniToken` [`0x35A18000230DA775CAc24873d00Ff85BccdeD550`](https://etherscan.io/address/0x35A18000230DA775CAc24873d00Ff85BccdeD550) |
| **Attacker EOA** | `0xe000008459b74a91e306a47c808061dfa372000e` |
| **Attacker contract** | `0x2f99fb66ea797e7fa2d07262402ab38bd5e53b12` |
| **Attack tx** | [`0xaee0f8d1235584a3212f233b655f87b89f22f1d4890782447c4ef742b37af58d`](https://etherscan.io/tx/0xaee0f8d1235584a3212f233b655f87b89f22f1d4890782447c4ef742b37af58d) |
| **Chain / block / date** | Ethereum mainnet / fork `19,290,920` (`19,290,921 − 1`) / Feb 23, 2024 |
| **Compiler** | Solidity **v0.8.7** (`UniswapAnchoredView`), optimizer **1 run / 200**; PoC compiled with Solc 0.8.34 |
| **Bug class** | A protective limit with the wrong effect: during a fast price jump, correct new prices are rejected and the old price stays in use |

---

## TL;DR

Compound got the price of UNI from Chainlink. To be safe, its oracle compared each new price with a second source: the
average price on Uniswap of the last 30 minutes, called the **anchor**. If the difference was more than 15%, the oracle
**threw the new price away and kept the old one**. On February 23, 2024, the price of UNI jumped from about $7.2 to more than $10 in half
an hour. Chainlink reported this correctly. But the 30-minute average was slow, so all correct prices looked "wrong". The
oracle stayed at **$8.34**, while UNI cost about **$9.81**.

1. The attacker borrows 193,020 USDC with a flash loan and deposits them at Compound.
2. Compound allows them to borrow $165,032. At a price of $8.34 this is **19,788 UNI** ([output.txt:1713](output.txt)). Their real value is
   about $194,000.
3. They sell the UNI for 194,293.56 USDC ([output.txt:1838](output.txt)).
4. They repay the flash loan and keep **1,273.31 USDC**. They never repay the UNI.
5. Compound has a debt of 19,788 UNI and a deposit of 193,020 USDC. As UNI gets more expensive, the deposit isn't enough.

---

## Background — Compound v2 pricing

On Compound you deposit one coin and borrow another. You must always deposit more value than you borrow. For USDC, the limit at
that time was 85.5%: for 193,020 USDC you could borrow $165,032. The oracle decides how many UNI this is.

The oracle, `UniswapAnchoredView`, works like this:

- **Chainlink** sends a new price when the market moves. This calls `validate()`.
- `validate()` calculates the **anchor**: the average price on Uniswap V3 of the last 30 minutes.
- Is the new price within 15% of the anchor? Then it is stored. Otherwise it is ignored, and the event `PriceGuarded` is
  written.

The idea: if Chainlink sends nonsense, Compound is protected.

---

## The vulnerable code

```solidity
} else if (isWithinAnchor(reportedPrice, anchorPrice)) {
    prices[config.symbolHash].price = uint248(reportedPrice);
    emit PriceUpdated(config.symbolHash, reportedPrice);
    valid = true;
} else {
    emit PriceGuarded(config.symbolHash, reportedPrice, anchorPrice);   // ⚠️ the new price is thrown away
}
```
([contracts_Uniswap_UniswapAnchoredView.sol:168-175](sources/UniswapAnchoredView_50ce56/contracts_Uniswap_UniswapAnchoredView.sol#L168-L175))

```solidity
return prices[config.symbolHash].price;     // ⚠️ the old price is used as if nothing had happened
```
([contracts_Uniswap_UniswapAnchoredView.sol:115](sources/UniswapAnchoredView_50ce56/contracts_Uniswap_UniswapAnchoredView.sol#L115))

---

## Root cause — why it was possible

**The check compared a fast price with a slow one, and in case of doubt it kept an even older one.** An average of 30 minutes always
comes late. In a fast move, it must differ from the real price. This is exactly the moment when the right price is most
important.

| February 23, 2024 | UNI |
|---|---:|
| Price stored in block 19,290,886 | **$8.34** |
| Chainlink's reports from block 19,290,889 to 19,290,919 | $8.62 to $9.71, **all rejected** |
| Average on Uniswap (anchor) in this time | about $7.3 to $7.7 |
| Real price in the attack, calculated from the attacker's sales | about $9.81 |

These numbers come from the oracle's public events. They aren't part of the saved trace.

An underpriced coin is dangerous if people can **borrow** it. The deposit was worth $193,020, and the borrowed UNI were worth more
than that. So nobody has a reason to repay.

### What is not the cause

- **A silent price reporter.** An older version of this page said that nobody had updated the price for a long time. This is
  wrong. Chainlink reported often. The stored price was only about seven minutes old.
- **A missing limit for the age of a price.** It wouldn't have helped here. A price of seven minutes would pass almost any
  such check.
- **Price manipulation.** The attacker didn't move any price. They only saw the difference first.

---

## Preconditions

- The market price moves by much more than 15% within the 30 minutes of the average.
- The stored price is so low that the borrowed coins are worth more than the deposit: here the price must be wrong by more
  than about 17%.
- The UNI market has coins to borrow, and Uniswap has buyers.
- A flash loan. Balancer gives it without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Balancer | 193,020.254960 USDC | [output.txt:1611](output.txt) |
| 2 | Deposit it at Compound | 819,359.22 cUSDC | [output.txt:1634](output.txt) |
| 3 | Use the deposit as collateral | — | [output.txt:1689](output.txt) |
| 4 | Ask Compound for the limit | $165,032.32 | [output.txt:1698-1706](output.txt) |
| 5 | **Borrow 165,032.32 / 8.34 UNI** | **19,788 UNI** | [output.txt:1713](output.txt) |
| 6 | Sell the UNI on Uniswap V3 | 65.8552 WETH | [output.txt:1793](output.txt) |
| 7 | Sell the WETH | 194,293.561859 USDC | [output.txt:1838](output.txt) |
| 8 | Repay the flash loan | −193,020.254960 USDC | [output.txt:1852](output.txt) |
| | **Rest** | **1,273.306899 USDC** | [output.txt:1869](output.txt) |

---

## Profit / loss accounting (per this PoC cycle)

| | USDC |
|---|---:|
| Flash loan | +193,020.254960 |
| Deposit at Compound | −193,020.254960 |
| UNI sold | +194,293.561859 |
| Flash loan repaid | −193,020.254960 |
| **Profit** | **+1,273.306899** |

What remains at Compound: a deposit of 193,020 USDC and a debt of 19,788 UNI. The bad debt of about $439,537 comes from all such
loans together. It isn't visible in this single transaction.

---

## Diagrams

### What happened to the correct prices

```mermaid
sequenceDiagram
    autonumber
    participant C as Chainlink
    participant O as Compound's oracle
    participant U as Uniswap average (30 min)
    participant A as Attacker

    C->>O: UNI = $8.34
    O->>U: average?
    U-->>O: within 15%
    Note over O: stores $8.34
    C->>O: UNI = $9.71
    O->>U: average?
    U-->>O: about $7.70
    rect rgb(255,235,238)
    Note over O: more than 15% away, price rejected<br/>$8.34 stays
    end
    A->>O: borrow UNI at $8.34
    A->>A: sell UNI at $9.81
```

### The decision

```mermaid
flowchart TD
    N["New price from Chainlink: $9.71"] --> Q{"Within 15% of the<br/>30-minute average?"}
    Q -- "Yes" --> S["Store the new price"]
    Q -- "No" --> K["Keep the old price: $8.34"]
    K --> B["Borrowers get UNI<br/>for too little collateral"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style S fill:#c8e6c9,stroke:#2e7d32
    style K fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style B fill:#ffcdd2,stroke:#c62828
```

---

## Remediation

1. **Use the Chainlink price without this anchor.** This is what Compound did later. See the Fix section.
2. **If a check fails, stop new loans.** Don't continue with the old price. In case of doubt, borrowing should be blocked, not
   repaying.
3. **Think about fast markets when you choose such a limit.** A limit of 15% and an average of 30 minutes can't work when a coin
   moves by 40% in half an hour. Test it with real price jumps of the past.
4. **Watch for rejected prices.** Many `PriceGuarded` events in a row are an alarm.

---

## Fix

**Store the Chainlink-reported price without the Uniswap anchor check.** `validate()` stores the
price the UNI reporter (Chainlink) posts as is, instead of dropping it when it is more than 15% away
from the 30-minute Uniswap V3 TWAP; the TWAP is read only when the owner has activated failover.
Storage layout and the external interface are unchanged. This is the change Compound shipped: Proposal 327
("Upgrade Compound v2 Oracle To Disable UAV", executed Sep 17, 2024) replaced this contract with a
`PriceOracle` that returns the Chainlink feed's answer with no anchor
([forum post](https://www.comp.xyz/t/cip-4-upgrade-compound-v2-oracle-to-disable-uav/4728)).

```diff
         TokenConfig memory config = getTokenConfigByReporter(msg.sender);
         uint256 reportedPrice = convertReportedPrice(config, currentAnswer);
-        uint256 anchorPrice = calculateAnchorPriceFromEthPrice(config);
 
         PriceData memory priceData = prices[config.symbolHash];
         if (priceData.failoverActive) {
+            uint256 anchorPrice = calculateAnchorPriceFromEthPrice(config);
             require(anchorPrice < 2**248, "Anchor too big");
             prices[config.symbolHash].price = uint248(anchorPrice);
             emit PriceUpdated(config.symbolHash, anchorPrice);
-        } else if (isWithinAnchor(reportedPrice, anchorPrice)) {
+        } else {
+            // No Uniswap anchor check: store the price Chainlink reported, so a
+            // fast move cannot leave the old price in place (Compound Proposal 327)
             require(reportedPrice < 2**248, "Reported too big");
             prices[config.symbolHash].price = uint248(reportedPrice);
             emit PriceUpdated(config.symbolHash, reportedPrice);
             valid = true;
-        } else {
-            emit PriceGuarded(config.symbolHash, reportedPrice, anchorPrice);
         }
     }
```

**Why it stops the exploit.** The UNI reporter did not stop posting. On Feb 23, 2024 UNI rose from
about $7.2 to above $10 in half an hour, and the oracle's own events show every Chainlink post from block
19,290,889 to 19,290,919 ($8.62 to $9.71) emitted `PriceGuarded`: the 30-minute TWAP anchor still
read about $7.3 to $7.7, so each post was more than 15% above it and the oracle kept the $8.34 it had stored at
block 19,290,886. With the fix those posts are stored, so at the fork block UNI is priced at
Chainlink's last answer, $9.713. The same attack then borrows 16,990 UNI instead of 19,788, sells
them for 56.5747 WETH and 166,919.861440 USDC, and cannot repay the 193,020.254960 USDC flash loan:
the repayment reverts with `ERC20: transfer amount exceeds balance`, no UNI leaves the cUNI market
and the attacker keeps nothing.

**Provenance.** Compound's fix replaced the anchored view with a new Chainlink-reading contract;
our patch makes the same change inside the verified `UniswapAnchoredView` the PoC attacks (no new
contract, no new storage). The fix acts on the price posts before the attack, which the fork state
already contains, so the patch test replays the last Chainlink post before the fork block (round
9227, answer 971300000, block 19,290,919) through the UNI reporter on the patched code, then runs the
unchanged attack. A staleness timeout on `prices[]` would not have stopped this attack:
the stored price was about seven minutes old.

**Verified with Foundry.** Patched source:
[patch/src/contracts/Uniswap/UniswapAnchoredView.sol](patch/src/contracts/Uniswap/UniswapAnchoredView.sol);
test: [test/CompoundUni_patch.sol](test/CompoundUni_patch.sol). The test etches
`patch/runtime/0x50ce56a3239671ab62f185704caedf626352741e.hex`, compiled from the verified source
with the exact on-chain compiler settings (the unmodified source reproduces the deployed bytecode)
and the on-chain immutables copied in.

```bash
_shared/run_poc.sh 2024-02-CompoundUni_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_stalePriceAttackProfits` (control, original code) | PASS: price $8.34, 19,788 UNI borrowed, attacker keeps 1,273.306899 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the $9.713 post is stored; the attack reverts with `ERC20: transfer amount exceeds balance`; cUNI cash and borrows, the attacker's USDC and Balancer's USDC unchanged |
| `test_patched_priceFollowsChainlinkAndBorrowsWork` (functionality) | PASS: the $9.713 post and the next post ($10.158692, also outside the anchor band on-chain) are both stored; an honest user with 10,000 USDC is refused the limit the $8.34 price would allow and borrows 833.227348 UNI within the limit at the current price |

The EVM Playground above has no Patched mode for this page: the fix changes how the price posts
before the attack were handled, and the Playground replays only the attack against the fork state,
which already holds the stale $8.34.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project. The fork requires an **Ethereum mainnet
archive** RPC at block `19,290,920`.

```bash
_shared/run_poc.sh 2024-02-CompoundUni_exp --mt testExploit -vvvvv
```

- RPC: a mainnet **archive** endpoint is required (the fork block is historical; most public RPCs
  prune the state). Configure it as the `mainnet` alias in `foundry.toml`.
- Result: `[PASS] testExploit()` — `Before attack: 0.000000 USDC`, `After attack: 1273.306899 USDC`.

Expected tail of [output.txt](output.txt):

```
Ran 1 test for test/CompoundUni_exp.sol:ContractTest
[PASS] testExploit() (gas: 914488)
  USDC balance:
     [INFO] Before attack: 0.000000
     [INFO] After attack: 1273.306899
  When compound update the price, incomplete liquidation leading to bad debts
...
Ran 1 test suite in 31.71s (28.03s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*Reference: DeFiHackLabs PoC —
[test/CompoundUni_exp.sol](test/CompoundUni_exp.sol); incident analysis
[`0xLEVI104` thread](https://twitter.com/0xLEVI104/status/1762092203894276481).*
