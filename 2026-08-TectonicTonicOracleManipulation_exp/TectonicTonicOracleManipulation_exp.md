# Tectonic TONIC Thin-Oracle Collateral Manipulation — Over-Borrow Against Inflated Spot Mark

<!-- non-defihacklabs: Crypto Training original detection & analysis (Twitter hack alerting) -->

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/oracle/price-manipulation · vuln/oracle/missing-validation · vuln/oracle/single-source

> **Reproduction:** [this folder](.) · offline `[PASS]` in [`output.txt`](output.txt) · `_shared/run_poc.sh 2026-08-TectonicTonicOracleManipulation_exp -vvvvv`

---

## Key info

| | |
|---|---|
| **Loss** | **~$75M** (PeckShield ~$74M; researcher Weilin Li ~$66M then +~$8M → ~$75M). PoC drains **55M USDC + 45M USDT** from tToken cash at the pre-borrow fork. |
| **Chain** | Cronos (chainId **25**) |
| **Protocol** | Tectonic (`@TectonicFi`) — Compound-fork money market |
| **Attacker EOA** | [`0x4266a0E6…3652`](https://explorer.cronos.org/address/0x4266a0E6A0f0ef90AbCFF3BB089932cA0CCe3652) |
| **Attack contract** | [`0xd3aaC8a1…f1F3`](https://explorer.cronos.org/address/0xd3aaC8a1a9e412E2C590463a8B6F90125e23f1F3) (deployed in setup tx) |
| **Position / borrower** | [`0x2dc6A36F…b618`](https://explorer.cronos.org/address/0x2dc6A36F4e5eeEFE112C01569de96dEa496Bb618) |
| **Profit sink (Cronos)** | [`0x7D4E7e5D…F2DC`](https://explorer.cronos.org/address/0x7D4E7e5DcB0CCc66B4F0f8b0F30DA5078Ad4F2DC) (~$60M trapped after halt) |
| **ETH bridge wallet** | [`0xc404160B…72DD`](https://etherscan.io/address/0xc404160B79BD8905061a1cAecBeCa2EEab3f72DD) (~$6M → ~2,600 ETH) |
| **TectonicSocket** | [`0xb3831584…eEc0`](https://explorer.cronos.org/address/0xb3831584acb95ED9cCb0C11f677B5AD01DeaeEc0) |
| **tTONIC / TONIC** | [`0xfe6934FD…20Ad`](https://explorer.cronos.org/address/0xfe6934FDf050854749945921fAA83191Bccf20Ad) / [`0xDD73dEa1…c5B2`](https://explorer.cronos.org/token/0xDD73dEa10ABC2Bff99c60882EC5b2B81Bb1Dc5B2) |
| **Borrow markets (PoC)** | `tUSDC` [`0xB3bbf1bE…F4c8e`](https://explorer.cronos.org/address/0xB3bbf1bE947b245Aef26e3B6a9D777d7703F4c8e) · `tUSDT` [`0xA683fdfD…44E5`](https://explorer.cronos.org/address/0xA683fdfD9286eeDfeA81CF6dA14703DA683c44E5) |
| **Oracle** | [`0xD360D8cA…754A`](https://explorer.cronos.org/address/0xD360D8cABc1b2e56eCf348BFF00D2Bd9F658754A) |
| **TONIC/USD feed** | [`0x14f75394…123F`](https://explorer.cronos.org/address/0x14f753940720C1Fa4247Cd464C7EA28c806d123F) (docs: **VVS Finance + Crypto.com**) |
| **Setup tx** | [`0x0fce5ae8…7d06`](https://explorer.cronos.org/tx/0x0fce5ae8d2eeb82c838e750d0e25af1564a2c7d05bf843dd1cfea102ce587d06) @ **90,896,190** |
| **Over-borrow tx** | [`0xddc9dc47…eca20`](https://explorer.cronos.org/tx/0xddc9dc47d330116332ae687ba939f6d6196c4cc5950b2cdb04ae826520eeca20) @ **90,897,110** |
| **Fork block** | **90,897,109** (one before over-borrow; oracle already pumped, tTONIC collateral posted) |
| **Alert** | [GoPlus](https://x.com/GoPlusSecurity/status/2094268398662537542) · [Weilin Li](https://x.com/hklst4r/status/2094079327176466563) · [The Block](https://www.theblock.co/news/defi/2026-08-30-crypto-com-linked-cronos-network-halts-after-tectonic-exploit-estimated-at-75-million-413069) |
| **Bug class** | Thin-liq TONIC as Compound-fork collateral (CF 20%) priced by manipulable VVS-sourced internal oracle → over-borrow |

---

## TL;DR

1. Tectonic listed **TONIC** (its own illiquid governance token) as collateral with a **20% collateral factor**.
2. The protocol’s **internal oracle** priced TONIC from a **VVS + Crypto.com** feed — effectively a **spot / thin-market** mark with no meaningful on-chain deviation/TWAP guard for this path.
3. Attacker **pumped TONIC ~100–200×** in ~20 minutes, posted huge **tTONIC** collateral on position `0x2dc6…`, then **borrowed real USDC/USDT/…** against the inflated mark (Mango-style).
4. Cronos **halted** block production; only ~**$6M** reached Ethereum; most funds stayed on Cronos.
5. This PoC forks at **90,897,109** (oracle inflated + collateral live) and re-borrows **55M USDC + 45M USDT**.

---

## Background

Tectonic is Cronos’s dominant Compound-fork lending market (pre-incident TVL ~$120M). Like Compound, borrows are gated by account liquidity: collateral value × collateral factor must cover debt, and collateral value comes from `oracle.getUnderlyingPrice(tToken)`.

Tectonic’s docs list **TONIC/USD** at `0x14f753…` with sources **VVS Finance** and **Crypto.com Exchange**. That feed is what the socket oracle (`0xD360D8…`) surfaces into `getUnderlyingPrice(tTONIC)`. Listing a thin DEX-traded governance token as borrowable collateral is the same economic failure mode as **Mango Markets (2022)** and the contemporaneous **Moonwell MAMO** drain.

---

## The vulnerable code

Cronos contracts are **not** available via Etherscan V2 / Sourcify at build time. Behaviour below is confirmed on a live Cronos archive fork; Solidity under [`sources/`](sources/) is **RECONSTRUCTED** teaching stubs marked as such.

**Oracle path (reconstructed):**

```solidity
// sources/TectonicOracle_D360D8/PriceOracle.sol (RECONSTRUCTED)
function getUnderlyingPrice(address tToken) public view returns (uint256) {
    int256 answer = AggregatorInterface(feeds[tToken]).latestAnswer();
    require(answer > 0, "price <= 0");
    uint8 feedDecimals = AggregatorInterface(feeds[tToken]).decimals(); // 12 for TONIC/USD
    // No TWAP / deviation / thin-liquidity circuit breaker
    return uint256(answer) * (10 ** (18 - feedDecimals));
}
```

On-fork at `90,897,109`:

| | Pre-pump (~90,896,189) | PoC fork |
|---|---|---|
| Feed `latestAnswer` (12 dec) | `10622` | `2076321` |
| `getUnderlyingPrice(tTONIC)` | `1.0622e10` (~$1.06e-8) | `2.076321e12` (~$2.08e-6) |
| Approx. multiple | 1× | **~195×** |

**Collateral factor** (live): `markets(tTONIC) = (true, 0.2e18, …)` — 20% CF.

**Borrow gate** (reconstructed Comptroller/Socket): `borrowAllowed` → `getAccountLiquidity`, which multiplies tTONIC balances by the oracle mark and CF. Inflated mark → huge liquidity → `tUSDC.borrow` / `tUSDT.borrow` succeed.

---

## Root cause

1. **Listing risk:** Illiquid TONIC accepted as collateral (CF 20%) despite thin VVS liquidity (reports: ~$1.3M liquidity / ~$11k daily volume).
2. **Oracle risk:** Internal TONIC/USD path tracks **VVS spot (+ CEX)** without an effective on-chain bound that would reject a ~100× move before borrows clear.
3. **Compound-fork amplification:** Once the mark is wrong, `getAccountLiquidity` trusts it; there is no separate “realizable liquidity” check on collateral.

Same family as Mango / Moonwell-MAMO: **thin collateral + manipulable mark + over-borrow**.

---

## Preconditions

- TONIC listed with non-trivial CF (20%).
- Ability to move the VVS-influenced TONIC mark (capital + thin pool).
- Capacity to mint/post **tTONIC** and enter markets on a borrower account.
- Deep enough tUSDC/tUSDT (and other) cash to drain — at fork, ~**55.24M USDC** and ~**45.65M USDT** sat in those markets.

---

## Attack walkthrough

```mermaid
flowchart TD
  A["Setup tx: deploy attack contracts<br/>seed USDC, buy TONIC on VVS"] --> B["Mint/post tTONIC collateral<br/>on position 0x2dc6…"]
  B --> C["Pump continues — feed rises<br/>~100-200x over ~20 min"]
  C --> D["Oracle getUnderlyingPrice tTONIC<br/>returns inflated 1e18 mark"]
  D --> E["Socket getAccountLiquidity<br/>shows ~$137M borrow capacity"]
  E --> F["Over-borrow tx: tUSDC/tUSDT/… borrow"]
  F --> G["Stables/other assets to sinks<br/>~$6M bridged to ETH before halt"]
```

### Historical path

1. **Setup** [`0x0fce5ae8…`](https://explorer.cronos.org/tx/0x0fce5ae8d2eeb82c838e750d0e25af1564a2c7d05bf843dd1cfea102ce587d06) @ 90,896,190 — deploy `0xd3aa…`, spend ~5M USDC from `0x7D4E…`, build position; position receives ~**3.09e22** raw tTONIC (8 decimals).
2. **Pump window** — feed moves `10622` → `2076321` by block 90,897,109.
3. **Drain** [`0xddc9dc47…`](https://explorer.cronos.org/tx/0xddc9dc47d330116332ae687ba939f6d6196c4cc5950b2cdb04ae826520eeca20) @ 90,897,110 — position borrows across markets; Transfer nets show ~**55.24M USDC** and ~**45.65M USDT** leaving tTokens alone (plus WCRO/WETH/WBTC/…).
4. **Containment** — Cronos validators halt; ~$6M already on Ethereum at `0xc404…`.

### PoC path (`test/TectonicTonicOracleManipulation_exp.sol`)

Fork **90,897,109**, prank as position `0x2dc6…`, call:

- `tUSDC.borrow(55_000_000e6)`
- `tUSDT.borrow(45_000_000e6)`

[`output.txt`](output.txt) (offline anvil):

```
Oracle TONIC underlying price (1e18): 0.000002076321000000
tTONIC collateral factor: 0.200000000000000000
Position tTONIC collateral: 309201610258517.41101656
Account liquidity (USD 1e18): 136835847.149861835932153050
USDC borrowed (profit): 55000000.000000
USDT borrowed (profit): 45000000.000000
[PASS] testExploit()
```

---

## Diagrams

```mermaid
sequenceDiagram
  participant Attacker
  participant VVS as VVS TONIC pool
  participant Feed as TONIC/USD feed
  participant Oracle as Tectonic oracle
  participant Socket as TectonicSocket
  participant tUSDC
  Attacker->>VVS: Buy thin TONIC (pump)
  VVS-->>Feed: Spot-influenced update
  Feed-->>Oracle: latestAnswer ~2.076e6 (12 dec)
  Attacker->>Socket: Collateral = tTONIC (CF 20%)
  Attacker->>tUSDC: borrow(55M USDC)
  tUSDC->>Socket: borrowAllowed / liquidity
  Socket->>Oracle: getUnderlyingPrice(tTONIC)
  Oracle-->>Socket: ~$2.08e-6 per TONIC (inflated)
  Socket-->>tUSDC: OK
  tUSDC-->>Attacker: 55M USDC
```

---

## Remediation

- **Delist** or set **CF = 0** for thin governance tokens; Tectonic’s own docs warned about low-liquidity oracle risk.
- Prefer **manipulation-resistant** oracles (bounded TWAP, multi-venue median with hard deviation caps, circuit breakers on >X% moves).
- Add **borrow caps** and **supply caps** tight enough that a full mark attack cannot clear eight-figure cash.
- Pause / guardian path for oracle anomalies (Cronos halt contained bridging but is not a substitute for protocol-level guards).

---

## Fix

**Reject TONIC feed answers above a per-market price ceiling in the oracle adapter.** Tectonic's
oracle, `TectonicOracleAdapter` at `0xD360D8…754A`, gets one check in `getUnderlyingPrice()`: if
the owner has set a ceiling for the market (`maxOracleAnswer[tToken]`, in the feed's own decimals)
and the feed's answer is above it, the call reverts. The ceiling is a new mapping with an
`onlyOwner` setter, the same owner that already registers feeds. It is declared last, so it takes
the next free slot (4) and slots 0-3 (`_owner`, `dollarAlikeTokens`, `tTokenToOracle`,
`tEtherAddress`) are unchanged. A market without a ceiling (the default) is priced exactly as before,
and no existing function signature changes.

```diff
     // TODO: Consider oracle exception?
     uint8 oracleDecimal = tTokenToOracle[tTokenAddress].decimals();
     (,int256 answer,,,) = tTokenToOracle[tTokenAddress].latestRoundData();
+    // Circuit breaker: reject an answer above the market's price ceiling (0 = no ceiling set)
+    uint maxAnswer = maxOracleAnswer[tTokenAddress];
+    require(maxAnswer == 0 || uint256(answer) <= maxAnswer, "Oracle answer above circuit breaker");
 
     // Return the result in 36 decimals (required by tectonic)
     uint deltaDecimals = 36 - oracleDecimal - underlyingDecimal;
@@
   }
 
+  /// @notice Highest feed answer (in the feed's own decimals) accepted per tToken; 0 = no ceiling.
+  /// Declared last so it takes the next free storage slot (4); existing slots are unchanged.
+  mapping(address => uint) public maxOracleAnswer;
+
+  function setMaxOracleAnswer(address _tTokenAddress, uint _maxAnswer) onlyOwner public {
+    maxOracleAnswer[_tTokenAddress] = _maxAnswer;
+  }
+
     
 }
```

**Why it stops the exploit.** The PoC's borrows only clear because the socket values the
position's tTONIC at the pumped mark: the TONIC/USD feed answers 2,076,321 (12 decimals, about
$2.08e-6 per TONIC), which gives the position $136.8M of borrowing power. With a ceiling on the
TONIC market (the test uses 100,000, i.e. $1e-7 per TONIC, about 10x the pre-pump answer of 10,622
quoted above), the oracle refuses that answer. `borrowAllowed` prices the account through the
oracle, so both `tUSDC.borrow(55,000,000 USDC)` and `tUSDT.borrow(45,000,000 USDT)` revert with
`Oracle answer above circuit breaker`. The position receives nothing, its debt does not grow, and
the markets keep their 55,239,481.80 USDC and 45,650,789.98 USDT of cash. The ceiling is a
governance parameter for a thin market, not a fixed number in the code, and it only caps the mark:
a pump that stays under the ceiling is still accepted and still inflates collateral. With the feed
at the test's ceiling the same position still gets about $1.60M of borrowing power, while at the
pre-pump mark it is about $4.51M in shortfall. The ceiling therefore has to sit close to fair value,
and it works together with the collateral-factor, delisting and borrow-cap measures in the
Remediation above rather than replacing them. The guard fails closed: while the TONIC feed is above
the ceiling, every call that prices an account holding tTONIC (borrowing, redeeming, liquidating)
reverts, so the TONIC market is effectively frozen until the price falls back or governance acts.
That is the intended behaviour, the same as a Compound-style "price unavailable".

**Provenance.** Derived. Tectonic has not published a fix or confirmed the cause:
[The Block](https://www.theblock.co/news/defi/2026-08-30-crypto-com-linked-cronos-network-halts-after-tectonic-exploit-estimated-at-75-million-413069)
reports only that Tectonic told users not to interact with the protocol and that Cronos halted the
chain; the cause (a ~100x pump of thinly traded TONIC, then borrowing against it) is researcher
Weilin Li's. The later Cronos post-mortem, as
[reported by The Block](https://theblock.co/news/ecosystems/2026-09-08-cronos-post-mortem-413724),
covers the chain-level response (halt and rollback) and describes no Tectonic code or parameter
change. The fix closes the gap in the deployed code: the adapter passes the feed's
`latestRoundData` answer straight into the price with no bound, next to its own
`// TODO: Consider oracle exception?`. A per-market maximum accepted answer is the usual circuit
breaker for that (the same idea as Chainlink's min/max answer bounds or a Compound-fork bound
validator). Only an upper bound is added, because inflated collateral is what this attack needs.
Delisting TONIC or setting its collateral factor to 0, as in the Remediation above, are config-only
alternatives that also stop it. Update to "The vulnerable code" above: the oracle's source, not
available when this write-up was built, is now verified on
[Sourcify](https://sourcify.dev/server/v2/contract/25/0xD360D8cABc1b2e56eCf348BFF00D2Bd9F658754A)
(the snippet above is a reconstruction; the real adapter reads `latestRoundData()` and scales the
answer to 36 minus feed and token decimals, which gives the same 2,076,321e6 for TONIC). The
patch is applied to that verified source.

**Verified with Foundry.** The verified source set is in [patch/verified/](patch/verified/) and the
patched file is
[patch/src/contracts/TectonicOracleAdapter/TectonicOracleAdapter.sol](patch/src/contracts/TectonicOracleAdapter/TectonicOracleAdapter.sol).
[patch/build-runtime.py](patch/build-runtime.py) compiles both with the verified settings
(solc 0.5.16, optimizer 10 runs, istanbul), checks that the original reproduces the on-chain runtime
apart from the metadata hash and that the storage layout only gains slot 4, and writes
[patch/runtime/0xd360d8cabc1b2e56ecf348bff00d2bd9f658754a.hex](patch/runtime/0xd360d8cabc1b2e56ecf348bff00d2bd9f658754a.hex),
which [test/TectonicTonicOracleManipulation_patch.sol](test/TectonicTonicOracleManipulation_patch.sol)
etches over the oracle before replaying the same borrows:

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2026-08-TectonicTonicOracleManipulation_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_overBorrowDrainsStables` (control, original code) | PASS: TONIC priced at 2.076321e12, $136,835,847 of borrowing power; the position takes 55,000,000 USDC and 45,000,000 USDT, leaving tUSDC with 239,481.80 USDC of cash |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: both borrows revert with `Oracle answer above circuit breaker` (feed 2,076,321 > ceiling 100,000); position gets 0 USDC / 0 USDT, debt unchanged, tUSDC keeps 55,239,481.80 USDC and tUSDT 45,650,789.98 USDT |
| `test_patched_priceInsideCeilingPassesThrough` (functionality) | PASS: feed answers at or below the ceiling pass through unchanged: at the pre-pump mark (10,622) and at the ceiling (100,000) the patched oracle returns the same price and the socket the same liquidity/shortfall as the original. At the pre-pump mark the position is $4,512,530 in shortfall and a 1 USDC borrow is rejected; at the ceiling it still has $1,603,286 of borrowing power (the residual exposure above); 100,001 reverts |
| `test_patched_honestSupplierBorrows` (functionality) | PASS: with the TONIC ceiling set, a new user supplies 10,000 USDC, gets $7,999.68 of borrowing power and borrows 1,000 USDT |
| `test_patched_otherMarketsUnchanged` (functionality) | PASS: with no ceiling set, tTONIC, tUSDC and tUSDT prices are identical to the original oracle's; a non-owner cannot set a ceiling |

The EVM Playground above has no **Patched** mode for this hack: it needs the vulnerable contract's
source in the page's data to show and recompile, and the oracle's verified source is on Sourcify,
which the page's data was not built from.

---

## How to reproduce

```bash
# Offline (preferred)
cd /workspaces/RustroverProjects/audits/evm-hack-registry
anvil --load-state 2026-08-TectonicTonicOracleManipulation_exp/anvil_state.json \
  --port 8561 --chain-id 25 &
cd 2026-08-TectonicTonicOracleManipulation_exp
TECTONIC_FORK_URL=http://127.0.0.1:8561 forge test --match-test testExploit -vvvvv

# Or via shared runner once registered
_shared/run_poc.sh 2026-08-TectonicTonicOracleManipulation_exp -vvvvv

# Online archive fork
CRONOS_RPC_URL=https://cronos.drpc.org forge test --match-test testExploit -vvv
```

**Note:** Official `https://evm.cronos.org` returned unhealthy during the halt window; `https://cronos.drpc.org` and `https://cronos-evm-rpc.publicnode.com` served archive state for this build.

*Reference: https://x.com/GoPlusSecurity/status/2094268398662537542*
