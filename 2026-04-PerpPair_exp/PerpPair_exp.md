# PerpPair (Denaria) Exploit — A Tiny Negative Balance Turns Into a Claim on the Whole Pool

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/logic/missing-validation · vuln/logic/incorrect-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not all compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources (active implementations at the fork block):
> [PerpPair](sources/PerpPair_B68396/src_PerpPair.sol) +
> [CurveMath](sources/CurveMath_78197f/src_util_CurveMath.sol) +
> [Vault](sources/Vault_61cE9B/src_Vault.sol).

---

## Key info

| | |
|---|---|
| **Loss** | The vault lost all its **165,647.74 USDC**. The attacker kept **165,617.74 USDC** after the flash loan fee |
| **Vulnerable contract** | `PerpPair` — [`0xB68396dD4230253d27589e2004Ac37389836AE17`](https://lineascan.build/address/0xb68396dd4230253d27589e2004ac37389836ae17#code) (`getLpLiquidityBalance`) |
| **Victim** | `Vault` (shared collateral vault) — [`0x61cE9B51010BA52F701444f0F3D1e563F6ae8d91`](https://lineascan.build/address/0x61cE9B51010BA52F701444f0F3D1e563F6ae8d91) — the pooled USDC collateral of every PerpPair user |
| **Attacker EOA** | `0x8D6778d7FAe00aD2e0bc12194cF03B756FED9Db3` |
| **Attacker contract** | `0xb87275489272ce1c4be358fc5856ea3273093cf8` (coordinator; the PoC re-deploys an equivalent `PerpPairAttackCoordinator`) |
| **Attack tx** | [`0xcb0744a0d453e5556f162608fae8275dabd14292bffbfcd8394af4610c606447`](https://lineascan.build/tx/0xcb0744a0d453e5556f162608fae8275dabd14292bffbfcd8394af4610c606447) |
| **Chain / block / date** | Linea / fork block 30,067,820 / Apr 2026 |
| **Compiler** | Solidity v0.8.30 (verified `PerpPair`/`CurveMath`/`Vault`), optimizer **enabled, 1 run** |
| **Bug class** | A negative number is changed to an unsigned type without a check, and becomes huge |

---

## TL;DR

PerpPair calculates how much each liquidity provider owns. Because of a rounding error, one of these numbers became slightly negative: about −0.00000003. The code then stored it as a number type that can't be negative. In such a type, −1 becomes the largest possible number. A safety limit cut it down to "everything in the pool". So the attacker, who had deposited only dollars, suddenly owned all of the pool's other asset, worth about 192,000 dollars. They took the profit in real USDC.

1. The attacker borrows 60,000 USDC and adds liquidity from one contract: **20,000 dollars, none of the other asset**
   ([output.txt:1683](output.txt)).
2. From a second contract they open a large trade of 100,000 dollars ([output.txt:1792](output.txt)). It leaves a small
   rounding error in the pool's numbers.
3. The pool calculates the liquidity provider's share of the other asset. The result should be 0. It is slightly negative
   ([output.txt:1873](output.txt)) and turns into **2.8777**, which is all the pool has ([output.txt:1895](output.txt)).
4. The liquidity provider takes a "profit" of **183,283.40 USDC** ([output.txt:1898](output.txt),
   [output.txt:1997](output.txt)).
5. A second round takes the last 42,364.34 USDC ([output.txt:2293](output.txt), [output.txt:2376](output.txt)).

---

## Background — what PerpPair does

PerpPair is an exchange for leveraged trades on Linea, made by Denaria. All users keep their USDC in one shared **vault**. The
exchange itself has no tokens. It only counts virtual amounts:

- **vUSD:** virtual dollars
- **vAsset:** the traded asset. Its price is 66,891.50 dollars here ([output.txt:1687](output.txt)).

Traders bet on the price. Liquidity providers (LPs) take the other side of these bets. If you have a profit, the vault pays it
with the USDC of all users.

**How does the pool know what an LP owns?** Each trade changes the share of every LP. Updating every LP would be too
expensive. So the pool stores one small table of four numbers (a 2×2 matrix) and updates it with every trade. An LP's current
balance is:

```
[ vUSD   ]     [ m00  m01 ]   [ deposited vUSD   ]
[ vAsset ]  =  [ m10  m11 ] × [ deposited vAsset ]
```

This is a clever and common idea. But it needs exact rounding.

---

## The vulnerable code

```solidity
function getLpLiquidityBalance(address user) public view returns (uint256 lpStableBalance, uint256 lpAssetBalance) {
    ...
    // Combine dot product + division + cast in one expression
    lpStableBalance = uint256((initialStableBalance * m00 + initialAssetBalance * m01) / d);
    lpAssetBalance = uint256((initialStableBalance * m10 + initialAssetBalance * m11) / d);     // ⚠️ can be negative

    if (lpStableBalance > globalLiquidityStable) lpStableBalance = globalLiquidityStable;
    if (lpAssetBalance > globalLiquidityAsset) lpAssetBalance = globalLiquidityAsset;           // ⚠️ hides the mistake
}
```
([internalPerpLogic.sol:32-58](sources/PerpPair_B68396/src_perpModules_internalPerpLogic.sol#L32-L58))

`uint256(...)` changes a signed number to an unsigned one. Solidity checks normal additions and subtractions, but **it doesn't
check this change**. A negative number becomes a number near 2²⁵⁶.

---

## Root cause — why it was possible

Denaria's [post-mortem](https://x.com/DenariaFinance/status/2042589690415427933) names two mistakes. Alone, each of them is
almost harmless.

**1. Uneven rounding.** When the pool updates its matrix, additions are rounded down and subtractions are rounded up. The result
is always a bit too small. A number that should be 0 can become slightly negative.

We can see it in the trace. After the big trade, the matrix for the attacker's LP is ([output.txt:1873](output.txt)):

| | Value | In normal numbers |
|---|---:|---:|
| m00 | 10,000,000,000,042,191,802,027 | 1.000000000004 |
| **m10** | **−12,885,029,256** | **−0.0000000000013** |

The attacker deposited about 20,000 vUSD and 0 vAsset. So their vAsset balance is 20,000 × m10 = **−0.000000026**.

**2. No check before the change of the type.** The following steps happen in one line of code:

| Step | vAsset of the attacker |
|---|---:|
| Correct result | 0 |
| With the rounding error | −0.000000026 |
| After `uint256(...)` | about 10⁵⁹ |
| After the limit "not more than the pool has" | **2.877665940053339964** |

The last number is the full amount in the pool. The pool then sells it on paper at the current price
([output.txt:1895-1896](output.txt)): 183,303.03 dollars. After a small loss of 19.63 dollars on the vUSD side, the profit is
**183,283.40** ([output.txt:1907](output.txt)).

The limit was meant as a protection. Here it changed an impossible number into a believable one, and nothing failed.

### What is not the cause

- **Price manipulation.** Denaria's post-mortem says this clearly. The asset price comes from an oracle and is the same before and
  after the trade ([output.txt:1687](output.txt), [output.txt:1871](output.txt)). The big trade is needed only because it
  creates the rounding error.
- **An unchecked oracle report.** The calls pass an empty report, and the contract checks it "if necessary"
  ([output.txt:1868](output.txt)). The price it uses is the normal one.
- **Trading against yourself.** In a correct exchange, one side loses what the other side wins. With the patch, the same attack
  ends with a loss of 19.63 dollars for the LP.

---

## Preconditions

- The LP deposits only vUSD. Then the correct vAsset balance is exactly 0, and the smallest error makes it negative.
- A trade that changes the matrix.
- USDC of other users in the vault.
- 60,000 USDC for a moment. A flash loan is enough.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Aave | 60,000 USDC | [output.txt:1612](output.txt) |
| 2 | The first LP contract deposits 30,000 USDC and adds liquidity | 20,000 vUSD, 0 vAsset | [output.txt:1683](output.txt) |
| 3 | The first trader contract deposits 15,000 USDC and buys | 100,000 vUSD | [output.txt:1792](output.txt) |
| 4 | **`realizePnL()` for the LP** | **+183,283.40** | [output.txt:1867-1907](output.txt) |
| 5 | Withdraw it from the vault | 183,283.40 USDC | [output.txt:1912](output.txt), [output.txt:1997](output.txt) |
| 6 | Second pair of contracts: 10,000 and 5,000 USDC, the same steps | +159,097.93 | [output.txt:2071](output.txt), [output.txt:2174](output.txt), [output.txt:2279](output.txt) |
| 7 | The vault has only 42,364.34 USDC left. Withdraw all of it | 42,364.34 USDC | [output.txt:2292-2376](output.txt) |
| 8 | Repay Aave | 60,030 USDC | [output.txt:2405](output.txt) |

### Profit / loss accounting (USDC)

| Item | Attacker |
|---|---:|
| Deposits of the four contracts | −60,000.00 |
| First withdrawal | +183,283.40 |
| Second withdrawal | +42,364.34 |
| Flash loan fee | −30.00 |
| **Profit** | **+165,617.74** ([output.txt:1566](output.txt)) |

The vault had 165,647.74 USDC of other users before the attack and 0.0007 USDC after it.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker's LP
    participant T as Attacker's trader
    participant P as PerpPair
    participant V as Vault

    A->>P: add 20,000 vUSD, 0 vAsset
    T->>P: buy for 100,000 vUSD
    Note over P: rounding error in the matrix
    A->>P: realizePnL()
    rect rgb(255,235,238)
    P->>P: vAsset = -0.000000026
    P->>P: as uint256: a huge number
    P->>P: limit: 2.8777, all the pool has
    end
    P->>V: credit +183,283.40
    A->>V: withdraw
    V-->>A: 183,283.40 USDC of other users
```

### What happens to the number

```mermaid
flowchart LR
    Z["Correct: 0"] --> N["Rounding error<br/>-0.000000026"]
    N -->|"uint256(...)"| H["About 10^59"]
    H -->|"limit"| P["The whole pool<br/>2.8777 vAsset"]
    N -->|"fixed code"| O["0"]

    style H fill:#ffcdd2,stroke:#c62828
    style P fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style O fill:#c8e6c9,stroke:#2e7d32,stroke-width:2px
```

---

## Why each magic number

- **20,000 vUSD and 0 vAsset.** The zero is important. With a normal amount of both, the balance is far from 0, and a tiny error
  changes nothing.
- **100,000 vUSD.** A big trade with 10× leverage. It changes the matrix and leaves the error.
- **Two rounds.** The first round is limited by the size of the pool's vAsset side, the second one by the money in the vault.
- **60,030 USDC.** The loan and Aave's fee of 0.05%.

---

## Remediation

1. **Never change a signed number to an unsigned one without a check.** Use `SafeCast`, or handle negative values first, as
   Denaria did.
2. **Round in one direction, and know which.** The result must never be better for the user. It must also never leave the
   allowed range.
3. **Don't let a limit hide an error.** If a balance is larger than the whole pool, something is wrong. Stop there.
4. **Test with zeros.** An LP with only one of the two assets is a simple test case, and it finds this bug.
5. **Test the sum.** The balances of all LPs together must never be more than the pool.

---

## Fix

**Clamp a negative LP balance leg to zero instead of wrapping it on the uint256 cast.**
`getLpLiquidityBalance()` rebuilds an LP's current balances as `initialBalances · M(t)·M⁻¹(t0)`.
The patch keeps both dot products as signed `int256` values and returns 0 for a negative leg,
where the deployed code cast them straight to `uint256`. Nothing else changes: no storage, no
interface, and positive legs (every normal LP balance) come out exactly as before. This is the
change Denaria made in its own codebase
([denaria-finance/denaria-perp-arbitrum@df7409e7](https://github.com/denaria-finance/denaria-perp-arbitrum/commit/df7409e7fb6c4aa797eb3e3dc9c5100be33ddd30),
"clamp negative LP-balance recovery legs to zero"), applied verbatim to the deployed Linea source:

```diff
         int256 m11 = actualM[1][1];
         int256 d = decimals.liquidityMDecimals;
 
-        // Combine dot product + division + cast in one expression
-        lpStableBalance = uint256((initialStableBalance * m00 + initialAssetBalance * m01) / d);
-        lpAssetBalance = uint256((initialStableBalance * m10 + initialAssetBalance * m11) / d);
+        // Compute the signed dot-product results first.
+        int256 stableResult = (initialStableBalance * m00 + initialAssetBalance * m01) / d;
+        int256 assetResult = (initialStableBalance * m10 + initialAssetBalance * m11) / d;
 
-        // Branchless-style min using ternary (compiler optimizes well)
+        // Clamp each leg to 0 if negative instead of wrapping on the uint256 cast: an
+        // ill-conditioned M(t)*M^-1(t0) can drive a leg negative, which would otherwise wrap
+        // to a huge value and inflate the LP balance up to the pool cap.
+        lpStableBalance = stableResult > 0 ? uint256(stableResult) : 0;
+        lpAssetBalance = assetResult > 0 ? uint256(assetResult) : 0;
+
+        // Cap at global liquidity.
         if (lpStableBalance > globalLiquidityStable) lpStableBalance = globalLiquidityStable;
         if (lpAssetBalance > globalLiquidityAsset) lpAssetBalance = globalLiquidityAsset;
     }
```

**Why it stops the exploit.** The attacker's LP deposits stable only (`addLiquidity(20000e18, 0, …)`),
so its asset leg should stay 0. After the 100,000 long, the rounding drift in the liquidity matrix
makes that leg slightly negative. On the deployed code the cast wraps it to a huge number and the
cap turns it into the pool's whole asset side: in the same state the LP's asset leg reads
2.877665940053339964 vAsset (all of `globalLiquidityAsset`) and `realizePnL()` books
**+183,283.399597** for it. With the patch the leg is 0, the stable leg is unchanged
(19,980.368204), and `realizePnL()` books a **loss of 19.631796** instead. The exploit's own
`require(pnlSign, "expected positive PnL")` then reverts, the whole transaction (flash loan
included) unwinds, and the vault keeps all **165,647.735882 USDC**.

**Provenance.** Denaria's
[post-mortem](https://x.com/DenariaFinance/status/2042589690415427933) gives two causes that only
work together: a rounding asymmetry in the matrix-based LP accounting (in `perpTrade.sol` the
`liquidityM` additions round down while the subtractions use `divCeil`, see
[Verichains' analysis](https://blog.verichains.io/p/denaria-finance-exploit-when-divceil)), which
drove one LP balance component slightly negative, and the unchecked `int256` → `uint256` cast in
`getLpLiquidityBalance()`, which turned it into a near-maximal balance that the cap converted into
a claim on the whole asset side. The post-mortem also states that no asset price manipulation was
involved. The verified fix is the cast, as Denaria shipped it.
The rounding asymmetry is left as is: once a negative leg reads as 0 (its true value), the drift no
longer creates value. Clamping is used rather than `SafeCast.toUint256` (suggested in
[BlockSec's roundup](https://www.blocksec.com/blog/weekly-web3-security-incident-roundup-apr-6-apr-12-2026))
because a revert would make every balance read of a drifted LP fail, so it could no longer remove
liquidity, realize PnL or withdraw.

**Verified with Foundry.** The patched file is
[patch/src/src/perpModules/internalPerpLogic.sol](patch/src/src/perpModules/internalPerpLogic.sol).
PerpPair was compiled with a custom Yul optimizer step sequence, so
[patch/build-runtime.py](patch/build-runtime.py) compiles with the full settings of the Lineascan
verification: it first checks that the verified sources reproduce the deployed runtime (identical
apart from the metadata hash), then writes the patched runtime
[patch/runtime/0xb68396dd4230253d27589e2004ac37389836ae17.hex](patch/runtime/0xb68396dd4230253d27589e2004ac37389836ae17.hex),
which [test/PerpPair_patch.sol](test/PerpPair_patch.sol) etches over PerpPair before running the
same attack:

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2026-04-PerpPair_exp --match-path test/PerpPair_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsVault` (control, original code) | PASS: attacker profit 165,617.735181 USDC; vault 165,647.735882 → 0.000701 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `expected positive PnL`; vault keeps 165,647.735882 USDC, attacker gains 0 |
| `test_patched_negativeLegClampedToZero` (same state, both versions) | PASS: LP asset leg 2.877666 vAsset (whole pool) → 0; realized PnL +183,283.40 → −19.63 |
| `test_patched_honestLpFlowUnchanged` (functionality) | PASS: an LP with both legs gets the same balances on both versions (15,102.418428 vUSD, 0.098313 vAsset), then removes its liquidity, realizes PnL and withdraws 14,994.791804 USDC |

The EVM Playground above has no Patched mode for this page: the site's builder cannot reproduce
PerpPair's bytecode without its custom optimizer steps, so the page has no source view of the
contract to patch.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project and runs **fully offline** against a local
anvil fork served from the bundled `anvil_state.json` (the test's `createSelectFork` points at a
`127.0.0.1` anvil port — [PerpPair_exp.sol:68](test/PerpPair_exp.sol#L68)):

```bash
_shared/run_poc.sh 2026-04-PerpPair_exp --mt testExploit -vvvvv
```

- No public RPC is required: the shared harness boots anvil from the local state snapshot and the
  test forks `http://127.0.0.1:8554` at block 30,067,820, then `vm.roll`/`vm.warp` to the attack
  block/timestamp ([PerpPair_exp.sol:67-72](test/PerpPair_exp.sol#L67-L72)).
- `foundry.toml` sets `evm_version = 'cancun'`; the verified on-chain contracts were compiled with
  Solidity v0.8.30 (optimizer enabled, 1 run), while the harness recompiles the test sources with
  Solc 0.8.34 ([output.txt:2](output.txt)).
- Result: `[PASS] testExploit()` with `Attacker USDC profit: 165617.735181`.

Expected tail:

```
[PASS] testExploit() (gas: 7165571)
Logs:
  Attacker Before exploit USDC Balance: 0.000000
  Attacker USDC profit: 165617.735181
  Attacker After exploit USDC Balance: 165617.735181

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 51.52s (49.99s CPU time)
```

---

*Reference: DefimonAlerts — https://x.com/DefimonAlerts/status/2041070927908126897 (PerpPair, Linea, ~165.6K USDC).*
