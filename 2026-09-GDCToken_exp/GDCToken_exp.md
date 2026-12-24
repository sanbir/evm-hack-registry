# GDCToken Exploit — Each Depositor Could Buy, Although Buying Was Forbidden

<!-- non-defihacklabs: Crypto Training original detection & analysis (Twitter hack alerting) -->

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/defi/pair-reserve-desync · vuln/reentrancy/single-function

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Test log (summary): [output.txt](output.txt).
> Verified vulnerable source: [sources/GDCToken_e33423/contracts_gdc_GDCToken.sol](sources/GDCToken_e33423/contracts_gdc_GDCToken.sol).
> Source test: [test/GDCToken_exp.sol](test/GDCToken_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | Pair drained **38.075473326480291171 WBNB** (~$27k). PoC attacker profit **35.153338226531554776 WBNB** after a 0.2 WBNB V3 flash fee. Live tx netted **~35.34 BNB**. |
| **Vulnerable contract** | GDCToken — [`0xE3342358E7CcBAEbDD1139aD0274c53c5b3EF822`](https://bscscan.com/address/0xe3342358e7ccbaebdd1139ad0274c53c5b3ef822#code) |
| **Victim pool** | PancakeSwap V2 GDC/WBNB — [`0x9CD8D04C30ED78AfeF7eD00Ab1A2a028d476331C`](https://bscscan.com/address/0x9cd8d04c30ed78afef7ed00ab1a2a028d476331c) (token0=WBNB, token1=GDC) |
| **Attacker EOA** | [`0xe327b58233DE729D58d35e36E4B6D45c8e00cDbb`](https://bscscan.com/address/0xe327b58233de729d58d35e36e4b6d45c8e00cdbb) |
| **Attack contract** | [`0x5fe1deb9d9a58e9424b7fafc77494ff782b7dc14`](https://bscscan.com/address/0x5fe1deb9d9a58e9424b7fafc77494ff782b7dc14) (live CREATE from the EOA; Foundry deploys the reconstructed `GDCExploit` to the same address) |
| **Attack tx** | [`0xf12ccb683c51cc1c5907d362f3219b3a49a597be1fdfe1fb36bb2361bb3db877`](https://bscscan.com/tx/0xf12ccb683c51cc1c5907d362f3219b3a49a597be1fdfe1fb36bb2361bb3db877) |
| **Chain / block / date** | BSC (chainId 56) / attack block **121,253,214** / fork **121,253,213** / 2026-09-11 |
| **Compiler** | Solidity **v0.8.22+commit.4fc1097e**, optimizer **enabled**, **1 run**, **viaIR** (per `sources/GDCToken_e33423/_meta.json` + verified settings) |
| **Bug class** | Wrong condition: each transfer from the pool to an account with a deposit counts as a *removal of liquidity*. So the ban on buying didn't work for depositors. The burn after a sale is only safe with this ban |

---

## TL;DR

GDC has an unusual rule: **nobody may buy it from the pool.** Users deposit BNB instead. The rule matters, because the token also has a dangerous function: after each sale, it
deletes the sold amount from the pool. As long as nobody can buy, this can't be used for an attack.

There is one exception to the ban. Who removes liquidity gets GDC from the pool too, and this must be possible. So the token checks if a transfer is such a removal.
But the check contains a mistake:

```solidity
if (removeLPLiquidity > 0 || hasDepositRecord) {
    isRemove = true;
}
```

For everybody who has made a deposit, the second part is always true. So **each purchase of a depositor counts as a removal**, and the ban doesn't apply.

1. The attacker borrows 400 WBNB. Two helper contracts deposit 0.1 BNB each. Now they are depositors.
2. Helper 1 buys 221 million GDC for 6.5 WBNB. This should be impossible.
3. Helper 1 sells them again. During the sale, the token pays a reward in BNB to helper 2. This starts the code of helper 2, which buys **1.63 billion GDC** for 365 WBNB. Now
   the pool has only 276 million GDC.
4. Then the token deletes 221 million GDC from the pool, as after each sale. **55 million** are left, together with 420 WBNB. GDC is now extremely expensive.
5. Both helpers sell. They get 229.90 and 177.07 WBNB.
6. After the loan and its fee of 0.2 WBNB, **35.15 WBNB** are left ([output.txt:360](output.txt)). The pool lost 38.08 of its 51.26 WBNB ([output.txt:357-359](output.txt)).

---

## Background

- **Deposit:** who sends BNB to the token gets GDC and a share of the liquidity. The contract stores the time in `addLiquidityUnlockTime`. This is the "deposit record".
- **Buying:** a transfer from the pool stops with `BuyingProhibited()`.
- **Selling:** costs 70%. The seller gets the value of only 30%. A part of the 70% goes to the person who invited the seller (the referrer).
- **Burn:** in the first stage, the token deletes the full sold amount from the pool. The source code says that this is on purpose ("1:1 burn, only for sales in stage one").

| The pool before the attack | Value |
|---|---:|
| WBNB | 51.257 |
| GDC | 1,974,050,757 |

---

## The vulnerable code

### 1. The wrong condition

```solidity
} else if (from == uniswapPair) {
    if (hasDepositRecord) {
        uint256 removeLPLiquidity = _isRemoveLiquidity(amount);
        if (removeLPLiquidity > 0 || hasDepositRecord) {       // ⚠️ always true here
            isRemove = true;
        }
    }
}
...
} else if (isRemove) {
    ...                                                       // allowed
} else if (from == uniswapPair) {
    revert BuyingProhibited();                                // never reached by a depositor
}
```
([GDCToken.sol:721-767](sources/GDCToken_e33423/contracts_gdc_GDCToken.sol#L721-L767), shortened)

The contract already has the right test. `_isRemoveLiquidity` looks at the WBNB in the pool: at a purchase, WBNB came **in**, so the result is 0
([UniswapOperations.sol:59-70](sources/GDCToken_e33423/contracts_shared_libraries_UniswapOperations.sol#L59-L70)). But its result is ignored.

### 2. The burn after a sale

```solidity
uint256 burn = amount < maxBurn ? amount : maxBurn;
address pair = uniswapPair;
_deflationTransfer(pair, BLACK_ADDRESS, burn);      // from the pool
IUniswapV2Pair(pair).sync();
```
([GDCToken.sol:534-540](sources/GDCToken_e33423/contracts_gdc_GDCToken.sol#L534-L540))

### 3. The payment in the middle of the sale

```solidity
_accumulateReferralRewards(user, refBNB);           // sends BNB and runs the code of the receiver
...
_burnSellAgainstPair(user, amount);                 // only afterwards
```
([GDCToken.sol:819-876](sources/GDCToken_e33423/contracts_gdc_GDCToken.sol#L819-L876), shortened)

While the sale is running, `swapping` is `true`. In this time, other sales cost no tax.

---

## Root cause

**The ban on buying is the protection of the whole system, and one wrong `||` switched it off for all depositors.**

Without purchases, nobody can hold a large part of the pool's GDC. Then the burn after a sale is small in comparison with the pool. With purchases, the attacker can first empty the
GDC side and then let the token delete most of the rest:

| In the pool | GDC | WBNB | WBNB for 1 million GDC |
|---|---:|---:|---:|
| Before the attack | 1,974 million | 51.26 | 0.026 |
| After both purchases | 276 million | 420.16 | 1.52 |
| **After the burn** | **55 million** | 420.16 | **7.67** |

**What helped the attacker, but isn't the main cause:**

- **The burn is larger than what the pool gets from the sale** (100% deleted, 30% received). If you only burn 30%, the attack still works: the pool loses 4.95 WBNB. We tested this (see the Fix
  section).
- **The BNB payment before the burn** lets the second helper act at the perfect moment. It also makes the last big sale free of tax.
- **The check for contracts can be bypassed.** `isContract` looks at the size of the code. While a constructor runs, it is 0. So the helpers could deposit. But a normal account
  can deposit too, and has the same exception afterwards.

---

## Preconditions

- A deposit of at least 0.1 BNB for each helper.
- The first stage is still active, so sales burn GDC from the pool.
- The pool has more than 21 million GDC. The burn stops at this limit.
- Money for the purchases. The PoC borrows 400 WBNB from a PancakeSwap V3 pool.

---

## Attack walkthrough

The saved log contains only the summary. To see each step, run the test with `-vvvvv`. The values are from this trace.

| # | Step | WBNB in the pool | GDC in the pool (million) |
|---|---|---:|---:|
| 0 | Start | 51.257 | 1,974.05 |
| 1 | Flash loan of 400 WBNB, two deposits of 0.1 BNB | 51.367 | 1,974.05 |
| 2 | Helper 1 buys **221.24 million GDC** for 6.5 WBNB | 57.867 | 1,752.81 |
| 3 | Helper 1 starts to sell. The token takes 70% as tax and sells most of it for 3.74 WBNB | 54.128 | 1,874.21 |
| 4 | Helper 2 gets its reward of 0.075 BNB and buys **1,631.64 million GDC** for 365 WBNB | 419.128 | 242.57 |
| 5 | The token uses the rest of the tax for liquidity | 420.158 | 276.03 |
| 6 | **The token deletes 221.24 million GDC** | 420.158 | **54.79** |
| 7 | Helper 1 gets **229.90 WBNB** for its 30% (66.37 million GDC) | 190.254 | 121.16 |
| 8 | Helper 1 sells 1 GDC. This calls helper 2 again. It sells 1,631.64 million GDC without tax for **177.07 WBNB** | 13.182 | 1,752.81 |
| 9 | Repay 400.2 WBNB | | |

### Profit accounting (WBNB)

| Item | WBNB |
|---|---:|
| Purchases (6.5 + 365) and deposits (0.2) | −371.70 |
| Sales (229.90 + 177.07) and reward (0.075) | +407.05 |
| Fee of the flash loan | −0.20 |
| **Profit** | **+35.15** |

In the real attack, it was about 35.34 BNB.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant H1 as Helper 1
    participant H2 as Helper 2
    participant T as GDC token
    participant P as GDC/WBNB pool

    H1->>T: deposit 0.1 BNB
    H2->>T: deposit 0.1 BNB
    H1->>P: 6.5 WBNB
    P-->>H1: 221 million GDC (ban doesn't work)
    H1->>T: sell 221 million GDC
    T->>H2: reward in BNB
    H2->>P: 365 WBNB
    P-->>H2: 1.63 billion GDC (ban doesn't work)
    T->>P: delete 221 million GDC and sync
    Note over P: 55 million GDC, 420 WBNB
    P-->>H1: 229.90 WBNB
    H1->>T: sell 1 GDC
    T->>H2: reward in BNB
    H2->>P: 1.63 billion GDC without tax
    P-->>H2: 177.07 WBNB
```

```mermaid
flowchart TD
    A["GDC leaves the pool<br/>to an account with a deposit"] --> Q{"Did WBNB come into the pool?"}
    Q -- "yes: it is a purchase" --> O{"Which code?"}
    O -- "original: deposit is enough" --> B(["Counts as a removal,<br/>purchase allowed"])
    O -- "patched" --> C(["BuyingProhibited"])
    Q -- "no: liquidity is removed" --> D(["Allowed"])
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style C fill:#c8e6c9,stroke:#2e7d32
    style D fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Use the result of the check.** Only a real removal of liquidity is an exception to the ban. This is the fix below: `|| hasDepositRecord` is deleted.
2. **Don't burn tokens out of the pool.** Even with the ban, this function stays dangerous. If a sale should reduce the supply, burn a part of the seller's tokens.
3. **Pay rewards at the end** or let users collect them. The code of a stranger must not run in the middle of a sale.
4. **Don't use the code size to recognize contracts.** During a constructor, it is 0.
5. **Test the exceptions of a ban**, not only the ban. Here, a test "a depositor tries to buy" would have found the error.

---

## Fix

**Count a pair-to-depositor transfer as an LP removal only when it really is one.** In
`_update`, a GDC transfer out of the pair to an address with a deposit record is marked
`isRemove` only if `_isRemoveLiquidity()` says it is a removal; the `|| hasDepositRecord`
short-circuit, which made that check dead code, is dropped. One condition changes; storage
layout, interface, deposits, the sell tax and the stage-one sell burn are untouched.

```diff
             } else if (from == uniswapPair) {
                 if (hasDepositRecord) {
                     uint256 removeLPLiquidity = _isRemoveLiquidity(amount);
-                    if (removeLPLiquidity > 0 || hasDepositRecord) {
+                    if (removeLPLiquidity > 0) {
                         isRemove = true;
                     }
                 }
```

**Why it stops the exploit.** Every value-moving step of the attack is a buy from the pair by a
helper with a deposit record: the 6.5 WBNB seed buy and the 365 WBNB injection buy inside the
referral callback. A buy sends WBNB into the pair before the pair sends GDC out, so
`_isRemoveLiquidity()` returns 0, `isRemove` stays false, and `_update` reaches
`revert BuyingProhibited()`. In the patched run the seed buy reverts, the pair reports
`Pancake: TRANSFER_FAILED`, and the whole flash-loan transaction reverts before any sell, burn or
`sync()`: the pair keeps its 51.257477451742533534 WBNB and 1,974,050,757.418 GDC, and the
attacker gains nothing.

**Provenance.** Derived. No post-mortem, fix commit or redeployed contract was found; the only
public source is the [ExVul alert](https://x.com/exvulsec/status/2098391015954809048). The fix is
item 1 of the Remediation list above and restores the check the code already computes. A smaller
burn alone (only the 30% `userGW` in `_burnSellAgainstPair`) was tested against the same attack
and is not enough: the pair still loses 4.953798289081245132 WBNB and the attacker nets
2.031663413426778201 WBNB. The 1:1 stage-one sell burn is documented in the source as intended
(`仅阶段一卖出 1:1 销毁`); its safety rests on `BuyingProhibited`, which this bug switched off for
every depositor. The removal test itself (`_isRemoveLiquidity`, which compares the pair's WBNB
balance with its reserve) is the protocol's own and is not changed here.

**Verified with Foundry.** Patched source: [patch/src/contracts/gdc/GDCToken.sol](patch/src/contracts/gdc/GDCToken.sol)
([patch/fix.diff](patch/fix.diff)); test: [test/GDCToken_patch.sol](test/GDCToken_patch.sol). The
test etches `patch/runtime/0xe3342358e7ccbaebdd1139ad0274c53c5b3ef822.hex`, the patched source
compiled with the on-chain settings (0.8.22, via-IR, 1 run), at the PoC's fork block 121,253,213.

```bash
_shared/run_poc.sh 2026-09-GDCToken_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_pairDrained` (control, original code) | PASS: pair drained 38.075473326480291171 WBNB, attacker profit 35.153338226531554776 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `Pancake: TRANSFER_FAILED` (GDC `BuyingProhibited`); pair WBNB and GDC unchanged, attacker WBNB unchanged |
| `test_patched_depositorCanRemoveLiquidityAndSell_butNotBuy` (functionality) | PASS: an EOA deposits 0.1 BNB, removes its LP dust (105.588 GDC + 0.0000027 WBNB out), sells that GDC (sell tax applied: 31.676 GDC reaches the pair, WBNB paid out); a 1 WBNB market buy by the same depositor still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the patched condition in `_update`
during the seed buy, right before `BuyingProhibited` reverts the transaction.

---

## How to reproduce

```bash
# from evm-hack-registry
_shared/run_poc.sh 2026-09-GDCToken_exp -vvvvv
# → [PASS] Pair WBNB drained 38.075… / attacker profit 35.153…
```

Offline: `anvil_state.json` is a fork snapshot at BSC block **121,253,213**. The test forks `http://127.0.0.1:8546`.

*Reference: [ExVul alert](https://x.com/exvulsec/status/2098391015954809048) · [attack tx](https://bscscan.com/tx/0xf12ccb683c51cc1c5907d362f3219b3a49a597be1fdfe1fb36bb2361bb3db877)*
