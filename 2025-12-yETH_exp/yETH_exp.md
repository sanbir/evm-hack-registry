# yETH Exploit — The Pool's Supply Calculation Went Wrong and Created Unbacked LP Tokens

> **Vulnerability classes:** vuln/arithmetic/precision-loss · vuln/arithmetic/underflow · vuln/logic/missing-validation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source (Vyper 0.3.10):
> [yETH weighted stableswap pool.sol](sources/yETH%20weighted%20stableswap%20pool_Ccd040/yETH%20weighted%20stableswap%20pool.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$9M** — the pool's entire LSD reserve: ~2,587 ETH-equivalent across 8 liquid-staking tokens |
| **Vulnerable contract** | `yETH weighted stableswap pool` (Yearn yETH) — [`0xCcd04073f4BdC4510927ea9Ba350875C3c65BF81`](https://etherscan.io/address/0xCcd04073f4BdC4510927ea9Ba350875C3c65BF81#code) |
| **Victim / pool** | The yETH pool itself + its LP token `yETH` [`0x1BED97CBC3c24A4fb5C069C6E311a967386131f7`](https://etherscan.io/address/0x1BED97CBC3c24A4fb5C069C6E311a967386131f7) |
| **Attacker EOA** | `0xfb63aa935cf0a003335dce9cca03c4f9c0fa4779` |
| **Attacker contract** | `0xbb2789b418fa18f9526ba79fa7038d4e6d753f73` |
| **Attack tx** | `0x53fe7ef190c34d810c50fb66f0fc65a1ceedc10309cf4b4013d64042a0331156` |
| **Chain / block / date** | Ethereum mainnet / 23,914,085 / December 2025 |
| **Compiler** | Vyper `0.3.10`, optimizer `1 run` |
| **Bug class** | The iterative calculation of the pool supply (`_calc_supply`) jumps too far after a very one-sided deposit. Its product term is cut down to 0, and the pool accepts a result that is much too high |
| **Reference** | banteg, "yETH exploit report" — https://github.com/banteg/yeth-exploit/blob/main/report.pdf |

---

## TL;DR

The yETH pool holds eight liquid staking tokens. After each deposit, it calculates how many yETH tokens may exist (the "supply"). This needs a formula
that can't be solved directly. So `_calc_supply()` starts with a guess and improves it round by round.

If the pool is extremely unbalanced, the guesses don't come closer to the answer. They jump up and down. One jump is so large that an intermediate value is
**rounded down to 0**. From then on, an important part of the formula is missing, and the result is too high.

1. The attacker first makes the pool unbalanced: 99.8% of its value is in five tokens, and almost nothing is left of the other three.
2. They deposit only the five big tokens again. The calculation breaks. The correct supply is about 9,008. The pool gets **10,927**
   and gives the attacker **8,412 yETH** instead of about 6,493 ([output.txt:3193](output.txt)).
3. They let the pool calculate again with good values. It notices that there are too many yETH, and removes 966 of them. But not from the attacker: it burns the yETH
   of the **stakers** ([output.txt:3337](output.txt)).
4. They exchange their yETH for tokens of the pool. They get more than they deposited.
5. They do this three times. Then the pool is empty: 2,587 tokens of the eight kinds are gone.
6. Now the supply is 0. A deposit of only 16 wei of value makes a subtraction in the same function go below zero. The attacker gets
   **2.35 · 10³⁸ yETH** ([output.txt:4622](output.txt)). In the real attack, they used these to empty the yETH/ETH pool on Curve too.

The PoC shows the steps up to and including the huge mint. The whole loss was about $9 million.

---

## Background — what the yETH pool does

The pool works with three numbers:

| Name | In the code | Meaning |
|---|---|---|
| Σ (sum) | `vb_sum` | Value of all tokens in the pool, in ETH |
| Π (product) | `vb_prod` | Shows how unbalanced the pool is. The more unbalanced, the larger |
| D (supply) | `supply` | How many yETH the pool should have given out |

They belong together. With a perfectly balanced pool, D is equal to Σ. An unbalanced pool is worth less for a user, so D must be **smaller** than Σ. The term with Π makes sure of that.

Two more facts matter:

- **The staking contract pays for differences.** If a new calculation gives a different supply, the pool creates or burns yETH in the staking contract
  ([`_update_supply`](sources/yETH%20weighted%20stableswap%20pool_Ccd040/yETH%20weighted%20stableswap%20pool.sol#L1150-L1169)). This was made for normal gains and small losses of the staking tokens.
- **Anyone may call** `add_liquidity`, `remove_liquidity` and `update_rates`.

At the start, the pool has a value of 2,929 ETH and Π is 1.22 ([output.txt:1551](output.txt)).

---

## The vulnerable code

```python
l = l * _vb_sum
s: uint256 = _supply                    # first guess
r: uint256 = _vb_prod                   # product term

for _ in range(255):
    assert s > 0
    sp: uint256 = unsafe_div(unsafe_sub(l, unsafe_mul(s, r)), d)      # ⚠️ (2) can go below zero
    for i in range(MAX_NUM_ASSETS):
        if i == _num_assets:
            break
        r = unsafe_div(unsafe_mul(r, sp), s)                          # ⚠️ (1) can become 0
    ...
    if unsafe_div(unsafe_mul(delta, PRECISION), s) <= MAX_POW_REL_ERR:
        return sp, r                                                  # no check of r
    s = sp
```
([yETH weighted stableswap pool.sol:1265-1293](sources/yETH%20weighted%20stableswap%20pool_Ccd040/yETH%20weighted%20stableswap%20pool.sol#L1265-L1293), shortened)

1. **The product can become 0.** In each round, `r` is multiplied by `sp / s` eight times, once per token. If the new guess `sp` is much smaller than the old guess `s`,
   nothing is left of `r` after the division.
2. **The subtraction can go below zero.** `unsafe_sub` doesn't stop in this case. It continues with a gigantic number.

Nobody checks the result. If `r` is 0, the formula is reduced to "D is a little more than Σ". That is the answer for a perfectly balanced pool, although this pool is
extremely unbalanced.

---

## Root cause — why it was possible

**The calculation is only reliable for normal pools, but the code never checks whether the pool is normal.**

We repeated the fifth deposit with the numbers from the trace and the same integer arithmetic:

| Round | Old guess for D | New guess | Π after the round |
|---:|---:|---:|---:|
| Start | 2,514.34 | | 0.0035 |
| 1 | 2,514.34 | 10,927.43 | 448.98 |
| 2 | 10,927.43 | **0.44** | **0** |
| 3 | 0.44 | 10,927.45 | 0 |
| 4 | 10,927.45 | 10,927.45 | 0 → "finished" |

In round 2, the new guess is about 25,000 times smaller than the old one. To the power of 8, that is a factor of about 10⁻³⁵. Π becomes 0 and can never become positive
again, because 0 times anything is 0. The correct answer would be 9,007.52.

**What made it worse:**

- **The first guess was bad.** Π starts at a tiny value here, because the deposit multiplies five balances by four while the other three stay the same.
- **The error could be repaired partly.** `remove_liquidity(0)` calculates Π again from the balances, but it doesn't touch the wrong supply
  ([:536-568](sources/yETH%20weighted%20stableswap%20pool_Ccd040/yETH%20weighted%20stableswap%20pool.sol#L536-L568)). The next `update_rates` then burns the difference in the staking contract. So the stakers paid, and the attacker kept all their yETH.
- **The first-deposit code could be used again.** It was made for the start of the pool. After the supply was 0, everybody could enter it.

**What was not the cause.** The function `_pow_down` rounds down, but this rounding isn't what makes Π zero. A deposit uses `_pow_up`. And Yearn's report says clearly that a small
start value alone isn't enough: the jumping guesses are essential.

---

## Preconditions

- The pool can be brought far out of balance. The attacker did it with four rounds of one-sided deposits and normal withdrawals.
- Enough of all the staking tokens. The PoC gives them to the test contract at the start and removes them at the end.
- 416.37 yETH for the first withdrawal.
- yETH in the staking contract that can be burned: 2,895 were burned in total.

---

## Attack walkthrough (with on-chain numbers from the trace)

**Preparation: make the pool unbalanced**

| Step | Trace | Σ after it | Π after it |
|---|---|---:|---:|
| Update the rates of six tokens | [:2111](output.txt) | 2,929.03 | 1.22 |
| Withdraw with 416.37 yETH | [:2224](output.txt) | 2,512.46 | 1.22 |
| Four times: deposit five or fewer kinds of tokens, then withdraw all kinds | [:2318-3025](output.txt) | 2,744.65 | 42.22 |

Now only 3.53 ETH of cbETH, 0.66 of wOETH and 0.63 of mETH are in the pool. The other five tokens have a value of 2,739.83 ETH.

**Three rounds of theft** (values in ETH, and yETH)

| | Round 1 | Round 2 | Round 3 |
|---|---:|---:|---:|
| Tokens deposited | 8,181.54 | 9,068.30 | 10,400.39 |
| Π after the big deposit | 0 ([:1587](output.txt)) | 0 ([:1607](output.txt)) | 0 ([:1628](output.txt)) |
| yETH received | 8,434.95 | 9,237.06 | 10,479.98 |
| yETH burned from the stakers | 966.01 ([:3337](output.txt)) | 951.70 ([:3892](output.txt)) | 977.58 ([:4351](output.txt)) |
| Tokens withdrawn | 9,230.46 | 10,108.23 | 11,056.19 |
| **Gain** | **1,048.92** | **1,039.93** | **655.80** |

The gains together are 2,744.65 ETH. That is exactly the value that was in the pool before the first round.

**The huge mint**

| Step | Trace | Result |
|---|---|---|
| The last withdrawal takes the whole supply of 10,103.23 | [:4375](output.txt) | Σ = 0, Π = 0, supply = 0 |
| Deposit 1 wei of seven tokens and 9 wei of mETH | [:4467](output.txt) | `l - s * r` goes below zero |
| | [:4622](output.txt) | 235,443,031,407,908,519,912,635,443,025,109,143,978 yETH |

### What the attacker has at the end

| Token | Amount | | Token | Amount |
|---|---:|---|---|---:|
| apxETH | 798.10 | | rETH | 204.30 |
| sfrxETH | 641.07 | | ETHx | 203.17 |
| wstETH | 359.66 | | mETH | 51.39 |
| cbETH | 279.07 | | wOETH | 50.54 |

Together these are 2,587.31 tokens ([output.txt:1651-1661](output.txt)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant P as yETH pool
    participant S as Staking contract

    A->>P: 4 rounds of one-sided deposits
    Note over P: three tokens are almost gone
    loop three times
        A->>P: deposit the five big tokens
        Note over P: guesses jump, product term = 0,<br/>supply is too high
        P-->>A: too many yETH
        A->>P: deposit some cbETH
        A->>P: remove_liquidity(0)
        Note over P: product term is correct again
        A->>P: update_rates
        P->>S: burn the surplus yETH of the stakers
        A->>P: withdraw with all yETH
        P-->>A: more tokens than deposited
    end
    Note over P: empty, supply = 0
    A->>P: deposit 16 wei
    P-->>A: 2.35 · 10^38 yETH
```

### Pool state (Pi / Sigma) evolution

```mermaid
flowchart TD
    S0["Start<br/>sum 2,929 · product 1.22"] --> S1["Pool made unbalanced<br/>sum 2,745 · product 42"]
    S1 --> S2["Big deposit<br/>sum 10,903 · product 0<br/>supply 10,927 instead of 9,008"]
    S2 --> S3["Some cbETH, remove 0, new rates<br/>sum 10,926 · product 43<br/>stakers lose 966 yETH"]
    S3 --> S4["Withdrawal<br/>sum 1,696"]
    S4 -->|"two more rounds"| S5["sum 0 · product 0 · supply 0"]
    S5 --> S6["Deposit of 16 wei<br/>2.35 · 10^38 yETH"]
    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S6 fill:#ffcdd2,stroke:#c62828
```

### Why the calculation gives a wrong result

```mermaid
flowchart TD
    A["Very one-sided deposit"] --> B["First guess is far away<br/>from the answer"]
    B --> C["Guesses jump:<br/>2,514 → 10,927 → 0.44"]
    C --> D["Product term × tiny number,<br/>eight times"]
    D --> Z{"Product term = 0?"}
    Z -- "original: not checked" --> E(["Result of a balanced pool:<br/>too many yETH"])
    Z -- "patched: stop" --> F(["The deposit is rejected"])
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#ffcdd2,stroke:#c62828
    style F fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Stop if the calculation leaves its valid range.** The product term must never become 0, and `l - s * r` must never go below zero. This is the fix below.
2. **Lock the first-deposit code** after the first use. An empty pool must not start again by itself.
3. **Limit what the staking contract pays.** A new calculation shouldn't burn 966 yETH of other users without a limit or a delay.
4. **Limit each mint.** A deposit should never give more yETH than the value of the deposit allows. Here, 16 wei gave 2.35 · 10³⁸ yETH.
5. **Test extreme inputs** with random values and compare the result with a slow, exact calculation.

---

## Fix

**Revert in `_calc_supply` when the product term collapses or the domain check fails.**
The Newton step `D[m+1] = (l - s * r) / d` is now checked arithmetic, so a step with
`l < s * r` (the domain `A·f^n·Σ < D·Π`) reverts instead of wrapping through `unsafe_sub`.
After the product update `r = r * sp / s` the function asserts `r > 0`, so an iteration
that truncates the product term to zero reverts instead of storing `Π = 0` and returning
an inflated supply. Nothing else changes: the storage layout and the external ABI are the
same, and no function signature moves.

```diff
         assert s > 0
-        sp: uint256 = unsafe_div(unsafe_sub(l, unsafe_mul(s, r)), d) # D[m+1] = (l - s * r) / d
+        sp: uint256 = (l - s * r) / d # D[m+1] = (l - s * r) / d, checked: reverts unless l >= s * r
         # update product term pi[m+1] = (D[m+1]/D[m])^n pi[m]
         for i in range(MAX_NUM_ASSETS):
             if i == _num_assets:
                 break
             r = unsafe_div(unsafe_mul(r, sp), s) # r * sp / s
+        assert r > 0 # dev: product term collapsed
         delta: uint256 = 0
```

**Why it stops the exploit.** On the original pool the fifth `add_liquidity` is the call that
stores `vb_prod = 0` (then `vb_sum = 10903169054856814420725`). The same sequence on the
patched pool logs through remove cycle 4 (`vb_prod = 42219827707740669313`,
`vb_sum = 2744650073551609343038`) and reverts inside that fifth `add_liquidity`, with empty
revert data, before `Received yETH` is printed. The whole `attack()` rolls back. The pool's
eight LSD balances stay at their pre-attack sum of `2587307296665196511887`
(2,587.307296665196511887 tokens), `supply()` and `yETH.totalSupply()` are unchanged, and the
attacker's profit above the 20,000-token seed is 0. On the original code that same run leaves
`2775` wei of LSD tokens in the pool and `2587307296665196509112` with the attacker, and the
final dust deposit mints `235443031407908519912635443025109143978181362622575235916` yETH.

**Provenance.** This is the numerical-safety change described in Yearn's
[2025-12-01 disclosure](https://github.com/yearn/yearn-security/blob/master/disclosures/2025-12-01.md):
check `A·Σ >= D·Π` and treat a product term of 0 as fatal, using checked arithmetic in the
solver instead of `unsafe_sub`. Yearn did not ship a patched pool. The exploited contract is
not a proxy, the disclosure's response was recovery, and yETH is self-governed under YIP-72,
so the code above is ours and covers only those solver checks. Bootstrap gating, the POL
lifecycle, and a mint cap from the same section are not in this patch. They are items 2 to 4 of the
Remediation section above.

**Verified with Foundry.** [patch/build-runtime.sh](patch/build-runtime.sh) compiles the verified
Vyper 0.3.10 source and checks that its runtime is a prefix of the pool code in
`anvil_state.json` (22,941 bytes, plus 34 bytes of immutables holding the yETH token). It then
compiles [patch/src/yETH weighted stableswap pool.vy](<patch/src/yETH weighted stableswap pool.vy>)
with the same compiler, checks the storage layout and the external ABI are unchanged, and
writes [patch/runtime/0xccd04073f4bdc4510927ea9ba350875c3c65bf81.hex](patch/runtime/0xccd04073f4bdc4510927ea9ba350875c3c65bf81.hex)
(23,028 bytes, immutables included). [test/yETH_patch.sol](test/yETH_patch.sol) etches that
runtime over the pool at block 23,914,085.

```bash
_shared/run_poc.sh 2025-12-yETH_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsPoolAssets` (control, original code) | PASS: pool LSD sum 2,587.307296665196511887 → 2775 wei; attacker profit 2,587.307296665196509112 LSD tokens |
| `testExploit` (original PoC, original code) | PASS: same drain; final add mints ~2.354e56 yETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: fifth `add_liquidity` reverts with empty data; pool LSD sum stays 2,587.307296665196511887; supply and yETH total supply unchanged; profit 0 |
| `test_patched_weightedAddRemoveStillWorks` (functionality) | PASS: a weight-split deposit of 29.290507967444947156 ETH of value mints 29.307567991300031172 LP and withdraws 29.321490448471318254 ETH of value (about 0.106% more) |

The EVM Playground above has no **Patched** mode for this hack: the pool is verified Vyper, and
the Playground bundle has no source view for `0xccd04073f4bdc4510927ea9ba350875c3c65bf81` (the
page anchors the story on the exploit file). The patch builder compiles Solidity only, so it
cannot mark this fix in the Source pane.

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2025-12-yETH_exp -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (fork block 23,914,085). `foundry.toml`
  uses an Infura archive endpoint.
- The PoC `deal`s working capital in all 8 LSD tokens, runs the manipulation sequence, then
  `_takeInitialsBack()` removes the seed so the printed "After exploit" balances are net profit.
- Result: `[PASS] testExploit()`. The smoking-gun line is `Received yETH: 2.354e56` after the FINAL
  DRAIN/ADD and the non-zero stolen LSD balances at "After exploit".

Expected tail:

```
=== After exploit ===
 sfrxETH Balance: 641.074575696016244679
 wstETH Balance: 359.660954158309014237
 ETHx Balance: 203.169624055563120825
 cbETH Balance: 279.067336257280184065
 rETH Balance: 204.302160863078446818
 apxETH Balance: 798.100750053197635282
 wOETH Balance: 50.542841971854161901
 mETH Balance: 51.389053609897701305
 yETH Balance: 235443031407908519912635443025109144355.018078460956624356
[PASS] testExploit() (gas: 7297892)
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: banteg, "yETH exploit report" — https://github.com/banteg/yeth-exploit/blob/main/report.pdf
· Original PoC: https://github.com/johnnyonline/yETH-hack*
