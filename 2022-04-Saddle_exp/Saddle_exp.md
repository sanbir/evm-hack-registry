# Saddle Finance sUSD Metapool Exploit — LP Tokens Are Counted at One Value and Paid Out at Another

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/incorrect-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Swap / SwapUtils](sources/MetaSwap_824dcD)
> (the deployed metapool proxy `0x824dcD…` runs the `Swap` logic via
> implementation `0x88cc4a…`), [LPToken](sources/LPToken_5f8655), and the
> underlying Curve sUSD base pool [Vyper_contract](sources/Vyper_contract_A5407e).

---

## Key info

| | |
|---|---|
| **Loss** | On-chain attack: **~$10M** (several sUSD metapools, Apr 30 2022). This reproduction uses one pool and makes **2,048,923.77 USDC** after repaying the flash loan ([output.txt:2105-2107](output.txt)). |
| **Vulnerable contract** | `MetaSwapUtils` library — [`0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17`](https://etherscan.io/address/0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17#code), used by the Saddle sUSD V2 metapool [`0x824dcD7b044D60df2e89B1bB888e66D8BCf41491`](https://etherscan.io/address/0x824dcD7b044D60df2e89B1bB888e66D8BCf41491#code) |
| **Victim pool** | Saddle sUSD V2 metapool: `sUSD` (`0x57Ab1e…`) and `saddleUSDV2` (`0x5f86558387293b6009d7896A61fcc86C17808D62`), the LP token of Saddle's own USD V2 pool (`0xaCb83E…`) |
| **Flash-loan source** | Euler `flashLoan` — [`0x07df2ad9878F8797B4055230bbAE5C808b8259b3`](https://etherscan.io/address/0x07df2ad9878F8797B4055230bbAE5C808b8259b3) (ERC-3156, 0 fee) |
| **Attack tx (reproduction)** | Foundry fork tx inside `testExploit()` ([output.txt:1577](output.txt)); live incident txs ran the same pattern on Apr 30 2022 |
| **Chain / block / date** | Ethereum mainnet / fork block **14,684,306** / **Apr 30 2022** |
| **Compiler** | `MetaSwap`/`Swap`/`SwapUtils`: Solidity **v0.6.12**, optimizer **enabled**, **10,000 runs**; Curve base pool: **Vyper v0.1.0b17** (see [_meta.json](sources/MetaSwap_824dcD/_meta.json), [Vyper _meta.json](sources/Vyper_contract_A5407e/_meta.json)) |
| **Bug class** | Unit mismatch: the pool's formula values the LP token at its virtual price, but swaps add and pay out plain token amounts |

---

## TL;DR

Saddle's sUSD pool traded sUSD against another pool's LP token, worth about 1.0033 dollars. The pool's formula counted those LP tokens at 1.0033, but paid them out as if each were worth 1. Every buyer got about 0.33% too many LP tokens. After a very large trade the pool was almost empty, so those extra tokens were worth about $2.1M. The attacker sold them straight back.

1. The attacker borrows **15,000,000 USDC** from Euler for free and swaps it to **14,800,272 sUSD** on Curve
   ([output.txt:1564-1565](output.txt)).
2. They sell all of it to the Saddle pool and receive **9,657,587 LP tokens** ([output.txt:1566](output.txt)). The
   correct amount was 9,625,654. The pool paid **31,933 too many**.
3. They sell the LP tokens back at once and receive **16,860,044 sUSD** ([output.txt:1567](output.txt)). That is
   2,059,772 more than they put in.
4. They swap to **17,048,924 USDC**, repay the loan and keep **2,048,923.77 USDC** ([output.txt:2107](output.txt)).

---

## Background — what Saddle does

Saddle is a Curve-style exchange for tokens that should have the same value. A **metapool** holds one such token and the
LP token of another pool. Here the two tokens are sUSD and `saddleUSDV2`, the LP token of Saddle's DAI/USDC/USDT pool.

An LP token slowly gains value, because its pool earns fees. Its value in dollars is the **virtual price**. In this block
it was about **1.003317**. A metapool must use it, because its formula works only if both balances are in dollars.

| Item | Value | Source |
|---|---:|---|
| sUSD in the metapool | 8,133,884.48 | balance before the swap |
| `saddleUSDV2` in the metapool | 9,710,063.53 | [output.txt:1871](output.txt) |
| Virtual price of `saddleUSDV2` | ≈ 1.003317 | `getVirtualPrice()`, [output.txt:1806](output.txt) |
| Swap fee | 0.04% | pool setting |

---

## The vulnerable code

This is the code of the library at `0x88cc4a…`, which the metapool calls for every swap:

```solidity
// MetaSwapUtils._calculateSwap (deployed version)
uint256[] memory xp = _xp(self, baseVirtualPrice);     // LP balance × virtual price: dollars
uint256 x =
    dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]).add(   // ⚠️ dx is in LP tokens, not dollars
        xp[tokenIndexFrom]
    );
uint256 y =
    SwapUtils.getY(self._getAPrecise(), tokenIndexFrom, tokenIndexTo, x, xp);
dy = xp[tokenIndexTo].sub(y).sub(1);                   // a dollar amount
dyFee = dy.mul(self.swapFee).div(FEE_DENOMINATOR);
dy = dy.sub(dyFee).div(self.tokenPrecisionMultipliers[tokenIndexTo]);   // ⚠️ paid out as LP tokens
```

`xp` is in dollars, so `dy` is in dollars too. When the buyer receives LP tokens, `dy` must be divided by the virtual
price. That step is missing. The opposite step is missing when LP tokens are sold.

The copy under [sources/MetaSwap_824dcD/](sources/MetaSwap_824dcD/contracts_meta_MetaSwapUtils.sol) already has the correct code. It was verified together with the
pool, but the pool doesn't run it. The pool calls the older library at `0x88cc4a…`.

---

## Root cause — why it was possible

**The swap mixes two units.** One line works in dollars and the next treats the result as LP tokens. The mistake is
0.33% of the trade.

### Why 0.33% was worth $2.1M

In a Curve-style pool, a token becomes very expensive when the pool has almost none left. The attacker's 14.8M sUSD took
99.5% of the pool's LP tokens. The last tokens cost more than 60 sUSD each at that point. The pool gave away 31,933 of
exactly these tokens.

| | LP tokens for 14,800,272 sUSD | sUSD when sold back |
|---|---:|---:|
| Deployed code | 9,657,586.88 | 16,860,043.91 |
| Correct code | 9,625,654.14 | 14,702,320.30 |

We ran the formula with the pool's real balances and settings. The deployed version gives the two traced amounts exactly.
The correct version turns the same trade into a loss of 97,952 sUSD, which is the cost of fees and price movement.

### What is not the cause

- **An old virtual price.** The pool reads a new one during the first swap ([output.txt:1806](output.txt)).
- **Rounding by 1.** `.sub(1)` changes the result by the smallest possible unit.
- **The Curve pool.** The attacker used it only to change USDC to sUSD and back.

---

## Preconditions

- The LP token's virtual price is not 1. The higher it is, the bigger the mistake.
- The pool still calls the old library. Saddle had corrected the code in December 2021, after the same bug was used
  against Nerve, but this pool was never moved to the new library.
- Enough sUSD to nearly empty the pool of LP tokens. A free flash loan was enough.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | In | Out | Trace |
|---|---|---:|---:|---|
| 0 | Flash loan from Euler, no fee | — | 15,000,000 USDC | [output.txt:1564](output.txt) |
| 1 | Curve `exchange(1,3)` | 15,000,000 USDC | 14,800,272.15 sUSD | [output.txt:1707](output.txt) |
| 2 | Saddle `swap(0,1)`: pays 31,933 LP too many | 14,800,272.15 sUSD | 9,657,586.88 LP | [output.txt:1824](output.txt) |
| 3 | Saddle `swap(1,0)`: sell them back | 9,657,586.88 LP | 16,860,043.91 sUSD | [output.txt:1908](output.txt) |
| 4 | Curve `exchange(3,1)` | 16,860,043.91 sUSD | 17,048,923.77 USDC | [output.txt:1997](output.txt) |
| 5 | Repay Euler | 15,000,000 USDC | — | [output.txt:2016-2018](output.txt) |
| 6 | **Profit** | — | **2,048,923.77 USDC** | [output.txt:2107](output.txt) |

The pool started with 8,133,884 sUSD and ended with 6,074,113. Its LP balance is the same as before. The missing
2,059,772 sUSD belonged to its liquidity providers.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant E as Euler
    participant C as Curve sUSD pool
    participant S as Saddle metapool

    A->>E: borrow 15,000,000 USDC
    A->>C: 15,000,000 USDC
    C-->>A: 14,800,272 sUSD
    rect rgb(255,235,238)
    A->>S: swap 14,800,272 sUSD for LP
    Note over S: result is in dollars<br/>but is paid out as LP tokens
    S-->>A: 9,657,587 LP (31,933 too many)
    end
    A->>S: swap 9,657,587 LP for sUSD
    S-->>A: 16,860,044 sUSD
    A->>C: 16,860,044 sUSD
    C-->>A: 17,048,924 USDC
    A->>E: repay 15,000,000 USDC
    Note over A: keeps 2,048,924 USDC
```

### Where the units go wrong

```mermaid
flowchart TD
    A["LP balance in the pool"] --> B["multiply by the virtual price<br/>now in dollars"]
    B --> C["formula gives the output in dollars"]
    C --> D{"divide by the virtual price?"}
    D -->|"deployed code: no"| E["pay the dollar number as LP tokens<br/>0.33% too many"]
    D -->|"correct code: yes"| F["pay the right number of LP tokens"]
    E --> G(["the pool is almost empty of LP<br/>31,933 extra tokens are worth about $2.1M"])

    style E fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **`15_000_000e6`** ([test/Saddle_exp.sol:36](test/Saddle_exp.sol#L36)): enough to buy almost all of the pool's LP
  tokens, where the extra ones are worth the most.
- **`exchange(1, 3, …)` and `exchange(3, 1, …)`** ([:59](test/Saddle_exp.sol#L59), [:69](test/Saddle_exp.sol#L69)): in
  the Curve pool, 1 is USDC and 3 is sUSD.
- **`swap(0, 1, …)` and `swap(1, 0, …)`** ([:79](test/Saddle_exp.sol#L79), [:87](test/Saddle_exp.sol#L87)): in the Saddle
  pool, 0 is sUSD and 1 is the LP token.
- **Minimum output `1`:** the attacker accepts any price on each step, because only the full round trip matters.

---

## Remediation

1. **Convert on the way in and on the way out.** If a formula works in dollars, multiply LP amounts by the virtual price
   before it, and divide by the virtual price after it.
2. **Put the unit in the name.** `dyInDollars` and `dyInLpTokens` would make this mistake visible in review.
3. **Test the round trip.** Swapping A to B and back must never return more than was put in. Test it with large trades and
   with a virtual price that is not 1.
4. **When you correct a library, move every pool that uses it.** Fixing the source code doesn't change contracts that
   are already deployed. Pause the ones that can't be moved.

---

## Fix

**Scale the base LP token by its virtual price in `MetaSwapUtils._calculateSwap`.** The metapool
runs `swap()` in the external library `MetaSwapUtils` at `0x88cc4a…` (a delegatecall). That
library's `_calculateSwap` builds `xp` with the saddleUSDV2 balance multiplied by the base pool's
virtual price, but it added `dx` and paid out `dy` for that token in raw LP units. The fix
multiplies `dx` by the virtual price when the LP token is sold and divides `dy` by it when the LP
token is bought. Nothing else changes: the library has no storage of its own, and every function
signature stays the same. This is the `_calculateSwap` part of the fix Saddle shipped in
[saddle-contract PR #469](https://github.com/saddle-finance/saddle-contract/pull/469).

```diff
         uint256[] memory xp = _xp(self, baseVirtualPrice);
         require(
             tokenIndexFrom < xp.length && tokenIndexTo < xp.length,
             "Token index out of range"
         );
-        uint256 x =
-            dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]).add(
-                xp[tokenIndexFrom]
-            );
+        uint256 baseLPTokenIndex = xp.length.sub(1);
+
+        uint256 x = dx.mul(self.tokenPrecisionMultipliers[tokenIndexFrom]);
+        if (tokenIndexFrom == baseLPTokenIndex) {
+            // When swapping from a base Swap token, scale up dx by its virtual price
+            x = x.mul(baseVirtualPrice).div(BASE_VIRTUAL_PRICE_PRECISION);
+        }
+        x = x.add(xp[tokenIndexFrom]);
         uint256 y =
             SwapUtils.getY(
                 self._getAPrecise(),
                 tokenIndexFrom,
                 tokenIndexTo,
                 x,
                 xp
             );
         dy = xp[tokenIndexTo].sub(y).sub(1);
+        if (tokenIndexTo == baseLPTokenIndex) {
+            // When swapping to a base Swap token, scale down dy by its virtual price
+            dy = dy.mul(BASE_VIRTUAL_PRICE_PRECISION).div(baseVirtualPrice);
+        }
         dyFee = dy.mul(self.swapFee).div(FEE_DENOMINATOR);
         dy = dy.sub(dyFee).div(self.tokenPrecisionMultipliers[tokenIndexTo]);
```

**Why it stops the exploit.** The profit comes from the two Saddle legs. In the original library the
LP leg is priced in raw LP units while the pool's invariant counts LP at `balance × virtual price`,
so the sUSD → LP → sUSD round trip at this block returns 16,860,043.91 sUSD for 14,800,272.15 sUSD
put in. With the fix both legs use the same units: the same round trip returns 14,702,320.30 sUSD,
less than it put in, and the Curve leg gives back 14,889,889.06 USDC. That is not enough to repay
the 15,000,000 USDC flash loan, so Euler's pull of the repayment fails (`ERC20: transfer amount
exceeds balance`) and the whole attack reverts. The metapool keeps its 8,133,884.48 sUSD and
9,710,063.53 saddleUSDV2, and the attacker ends with 0 USDC (2,048,923.77 USDC on the original code).

**Provenance.** Saddle fixed this in December 2021 (PR #469, "Fix incorrect fee math in
MetaSwapUtils", merged 2021-12-09) after the same bug was used against Nerve. The sUSD V2 metapool
still linked the old library and was drained on Apr 30 2022
([Immunefi](https://immunefi.com/blog/bug-fix-reviews/hack-analysis-saddle-finance-april-2022/),
[BlockSec](https://blocksec.com/blog/how-to-exploit-the-same-vulnerability-of-meta-pool-in-two-different-ways-nerve-bridge-saddle-finance-what-you-see-is-not-what-you-get)).
The patch adopts only the PR's `_calculateSwap` hunk, the code `swap()` and `calculateSwap()` run.
The PR's other hunks fix sibling paths this attack does not use (withdrawing one token as the LP
token, `swapUnderlying`). They are left out. The PR file was also reformatted by a newer prettier;
the patch keeps the deployed file's formatting and its one-statement last line. Two notes:
- The virtual price is current: in this run, leg 2 refreshes the cache from the base pool (`getVirtualPrice()` on `0xaCb83E…`,
  the Saddle USD V2 pool, which is saddleUSDV2's base pool, not the Curve sUSD pool).
- `sources/MetaSwap_824dcD/contracts_meta_MetaSwapUtils.sol` is the copy verified with the
  metapool, and it already has the fixed `_calculateSwap`. The code that runs is the separately
  deployed library `0x88cc4a…`, verified on its own with the old code. Etherscan lists that library
  as the metapool's "implementation", but it is a linked library.

The raw profit in the log, `2048923767697`, has 6 decimals: 2,048,923.77 USDC.

**Verified with Foundry.** The patched library is
[patch/src/contracts/meta/MetaSwapUtils.sol](patch/src/contracts/meta/MetaSwapUtils.sol).
[patch/build-runtime.py](patch/build-runtime.py) fetches the library's verified source and
compiles it with solc 0.6.12. It checks that the unpatched source reproduces the deployed runtime
byte for byte, then compiles the patched file and writes
[patch/runtime/0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17.hex](patch/runtime/0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17.hex).
[test/Saddle_patch.sol](test/Saddle_patch.sol) etches that runtime over the library and runs the
same attack at the same block:

```bash
ETHERSCAN_API_KEY=... python3 patch/build-runtime.py   # from the PoC folder
_shared/run_poc.sh 2022-04-Saddle_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_roundTripDrainsPool` (control, original code) | PASS: 14,800,272.15 sUSD in, 16,860,043.91 sUSD out; attacker keeps 2,048,923.77 USDC; metapool loses 2,059,771.77 sUSD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the flash-loaned attack reverts; metapool sUSD and saddleUSDV2 balances unchanged, attacker 0 USDC |
| `test_patched_roundTripLosesValue` (attack legs with 15M USDC pre-funded, no loan) | PASS: 14,800,272.15 sUSD in, 14,702,320.30 sUSD out; 14,889,889.06 USDC left of 15,000,000 |
| `test_patched_honestSwapsPriceLpAtVirtualPrice` (functionality) | PASS: 9,978.08 sUSD buys 9,958.82 saddleUSDV2 (equals `calculateSwap`), worth 9,991.86 at virtual price 1.00332; swapping back returns 9,970.10 sUSD |

The Playground on this page has no Patched mode: the bundle has no source view for the metapool or
its `MetaSwapUtils` library, so there is no patched source to replay or mark.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-04-Saddle_exp --mt testExploit -vvvvv
```

- The fork is served **offline** from the bundled `anvil_state.json`: `setUp()` does
  `cheats.createSelectFork("http://127.0.0.1:8545", 14_684_306)`
  ([test/Saddle_exp.sol:31-33](test/Saddle_exp.sol#L31-L33)), i.e. it points at the local anvil
  port, not a public RPC. `foundry.toml` sets `evm_version = 'cancun'`.
- Expected result: `[PASS] testExploit()` with `USDC hacked: 2048923767697`.

Expected tail (from [output.txt:1561-1569](output.txt) and
[output.txt:2111-2113](output.txt)):

```
Ran 1 test for test/Saddle_exp.sol:ContractTest
[PASS] testExploit() (gas: 943042)
Logs:
  USDC loaned: 15000000000000
  SUSD exchanged: 14800272147571999524518901
  saddleUsdV2 swapped: 9657586884342671474923252
  SUSD swapped: 16860043913565513300299221
  USDC exchanged: 17048923767697
  USDC hacked: 2048923767697

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 30.06s (28.43s CPU time)
```

---

*Reference: Immunefi — "Hack Analysis: Saddle Finance, April 2022", https://medium.com/immunefi/hack-analysis-saddle-finance-april-2022-f2bcb119f38 ; BlockSec — "How to Exploit the Same Vulnerability of MetaPool in Two Different Ways (Nerve Bridge & Saddle Finance)", https://blocksecteam.medium.com/how-to-exploit-the-same-vulnerability-of-metapool-in-two-different-ways-nerve-bridge-saddle-774c271c8243 .*
