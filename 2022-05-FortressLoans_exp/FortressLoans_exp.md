# Fortress Loans Exploit — Price Oracle Counts Signers With No Stake → Forged FTS Price → Every Market Borrowed Out

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/oracle/missing-validation · vuln/governance/proposal-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served offline from the shared
> `anvil_state.json` harness (`createSelectFork` points at a local anvil port,
> `http://127.0.0.1:8546`). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source:
> [Chain.sol](sources/Chain_c11b68/contracts_Chain.sol),
> [FortressPriceOracle.sol](sources/FortressPriceOracle_00fcf3/FortressPriceOracle.sol),
> [GovernorAlpha.sol](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol),
> [PriceFeed.sol](sources/PriceFeed_Aa24b6/contracts_PriceFeed.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**3,000,000 USD** — 1,048 ETH + 400,000 DAI drained on mainnet (BSC-side extraction left the attacker with **3,012,459.84 USDT** in the reproduction, later bridged via cBridge and swapped to ETH/DAI). |
| **Vulnerable contract** | Umbrella `Chain` (the price oracle) — [`0xc11b687cd6061a6516e23769e4657b6efa25d78e`](https://bscscan.com/address/0xc11B687cd6061A6516E23769E4657b6EfA25d78E#code) |
| **Other contracts used** | `FortressPriceOracle` — [`0x00fcf33bfa9e3ff791b2b819ab2446861a318285`](https://bscscan.com/address/0x00fcf33bfa9e3ff791b2b819ab2446861a318285#code); Fortress `GovernorAlpha` — [`0xE79ecdb7fedd413e697f083982bac29e93d86b2e`](https://bscscan.com/address/0xE79ecdB7fEDD413E697F083982BAC29e93d86b2E#code) |
| **Victim protocol** | Fortress Loans (a Compound-V2 fork) — `Unitroller` [`0x67340Bd16ee5649A37015138B3393Eb5ad17c195`](https://bscscan.com/address/0x67340Bd16ee5649A37015138B3393Eb5ad17c195), all 13 `fToken` lending markets |
| **Attacker EOA** | [`0xA6AF2872176320015f8ddB2ba013B38Cb35d22Ad`](https://bscscan.com/address/0xA6AF2872176320015f8ddB2ba013B38Cb35d22Ad) |
| **Attacker contract** | [`0xcD337b920678cF35143322Ab31ab8977C3463a45`](https://bscscan.com/address/0xcd337b920678cf35143322ab31ab8977c3463a45) |
| **Attack tx (exploit)** | [`0x13d19809b19ac512da6d110764caee75e2157ea62cb70937c8d9471afcb061bf`](https://bscscan.com/tx/0x13d19809b19ac512da6d110764caee75e2157ea62cb70937c8d9471afcb061bf) (Proposal 11 execute + oracle poison + drain) |
| **Chain / block / date** | BSC / block 17,634,663 / 2022-05-08 |
| **Compiler** | GovernorAlpha & FortressPriceOracle: `v0.5.17`; Chain: `v0.6.8`; PriceFeed: `v0.6.11` (see `_meta.json`) |
| **Bug class** | Broken signature quorum: the oracle counts the signatures it is given, including those from addresses that are not validators |

---

## TL;DR

Anyone could set the price of Fortress's own token, FTS. The price came from the Umbrella oracle, which was meant to accept only data signed by at least four validators. It counted how many signatures it received, not how many came from validators. The attacker sent four made-up signatures and a price about 10¹⁸ times too high, then borrowed everything in all 13 Fortress markets against 100 FTS.

The attack needed two things:

1. **FTS had to count as collateral.** The attacker proposed this through Fortress's governance (Proposal 11), and
   the vote passed. Executing it calls `Unitroller._setCollateralFactor(fFTS, 0.7e18)`, so users can borrow up to
   70% of the value of their FTS ([output.txt:1768-1780](output.txt)). At the honest price of about $0.045, the
   attacker's 100 FTS would have allowed a loan of about $3.

2. **The FTS price had to be forged.** In the same transaction the attacker calls
   [`Chain.submit(...)`](sources/Chain_c11b68/contracts_Chain.sol#L90-L148) with the price of `FTS-USD` set to
   **`4e34`** and four signatures. The signatures recover to four random-looking addresses. The oracle looks up
   each one's stake, gets **0** four times ([output.txt:1797-1813](output.txt)), and accepts the data anyway.

With that price, the attacker deposits 100 FTS and calls `borrow(getCash())` on all 13 markets. The borrowed
tokens are swapped to USDT. The reproduction ends with **3,012,459.84 USDT** ([output.txt:6497](output.txt)). On
the real chain, the money was bridged out and became **1,048 ETH + 400,000 DAI**.

---

## Background — what Fortress Loans does

Fortress Loans is a Compound-V2 fork on BSC: users supply assets to `fToken` markets and borrow
against them, with borrowing power computed by a `Comptroller` (behind the `Unitroller` proxy)
using a per-market `collateralFactorMantissa` and a central `FortressPriceOracle`. FTS is the
protocol's governance token; fFTS is the wrap of FTS supplied as collateral.

Two external subsystems are load-bearing for the exploit:

- **`GovernorAlpha`** — Compound-style on-chain governance. A proposal passes when `forVotes >
  againstVotes` and `forVotes ≥ quorumVotes()`; once queued in the `Timelock` it can call any
  privileged function on the protocol (here, `Unitroller._setCollateralFactor`).
- **Umbrella `Chain`** — a price oracle run by a separate project, Umbrella Network. Validators lock tokens in
  a `StakingBank` contract and sign price updates off-chain. Anyone may deliver an update by calling
  `Chain.submit()`, because the signatures are supposed to prove that it is genuine. `submit()` stores each
  `key → value` pair in the `fcds` mapping ([Chain.sol:90-148](sources/Chain_c11b68/contracts_Chain.sol#L90-L148)), and
  `FortressPriceOracle` reads the FTS-USD price from there.

On-chain parameters at the fork block (block 17,490,837, just before the attack sequence), as
observed in the trace:

| Parameter | Value | Note |
|---|---|---|
| `GovernorAlpha.proposalThreshold()` | `100,000e18` (1 % of FTS) | to create a proposal ([GovernorAlpha.sol:14](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol#L14)) |
| `GovernorAlpha.quorumVotes()` | `400,000e18` (4 % of FTS) | to pass a proposal ([GovernorAlpha.sol:11](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol#L11)) |
| `GovernorAlpha.votingPeriod()` | `86,400` blocks (~3 days @ 3 s) | ([GovernorAlpha.sol:23](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol#L23)) |
| `Timelock.delay()` | short; `eta` only ~1 day ahead | proposal queued at eta `1,652,041,510`, executed same day |
| `FortressPriceOracle.ftsKey` | `0x…004654532d555344` ("FTS-USD") | key read via `getUmbrellaPrice(ftsKey)` |
| Pre-attack `getUnderlyingPrice(fFTS)` | **`44,812,050,000,000,000`** (~$0.045 per FTS) | returned while Proposal 11 was executing ([output.txt:1779](output.txt)) |
| Post-poison `getUnderlyingPrice(fFTS)` | **`40,000,000,000,000,000,000,000,000,000,000,000`** (`4e34`) | after `Chain.submit` ([output.txt:1830](output.txt)) |
| Post-poison `PriceFeed.fetchPrice()` (MAHA-USD) | **`2e34`** | MAHA was poisoned with the same `submit` ([output.txt:1843](output.txt)) |
| Proposal 11 payload | `_setCollateralFactor(fFTS, 0.7e18)` | 70 % LTV on the FTS market ([output.txt:1768](output.txt)) |
| Attacker's seeded FTS | `100 FTS` (cheated into the attack contract) | produces `499,999,999,999` fFTS ([output.txt:1900](output.txt)) |
| Final attacker USDT (reproduction) | `3,012,459.836081…` USDT | ([output.txt:6497](output.txt)) |

A token worth about $0.045 is reported as `4e34`, and the Comptroller lends against 70% of that value.

---

## The vulnerable code

### 1. `Chain.submit()` counts signatures, not validators (the bug)

```solidity
bytes32 affidavit = keccak256(testimony);
uint256 power = 0;

uint256 staked = stakingBank.totalSupply();
address prevSigner = address(0x0);

uint256 i = 0;

for (; i < _v.length; i++) {
  address signer = recoverSigner(affidavit, _v[i], _r[i], _s[i]);
  uint256 balance = stakingBank.balanceOf(signer);

  require(prevSigner < signer, "validator included more than once");
  prevSigner = signer;
  if (balance == 0) continue;            // not a validator: skipped here...

  emit LogVoter(lastBlockId + 1, signer, balance);
  power += balance;
}

require(i >= requiredSignatures, "not enough signatures");   // ⚠️ ...but i has counted it
// we turn on power once we have proper DPoS
// require(power * 100 / staked >= 66, "not enough power was gathered");
```
([Chain.sol:120-142](sources/Chain_c11b68/contracts_Chain.sol#L120-L142))

After the loop, `i` equals the number of signatures **supplied**. `continue` skips a stranger's signature for
`power`, but `i++` still runs. So the check only asks whether the caller sent four signatures.

That matters because of how signature recovery works. `ecrecover` does not answer "is this signature valid?". It
returns the address that would have produced the signature, and almost any well-formed `r`, `s` and `v` give some
address. Making up four "signatures" is free. The proof is in checking that the recovered address is a validator.

A second check, on the share of stake behind the signatures, would also have stopped the attack. It is commented
out.

The trace shows the result. Each recovered signer has a stake of zero, and the final event reports a total
`power` of 0 ([output.txt:1797-1813](output.txt)):

```
ecrecover(0x7b897a55…) → 0x4F2a40DC…    StakingBank.balanceOf → 0
ecrecover(0x7b897a55…) → 0x69e54437…    StakingBank.balanceOf → 0
ecrecover(0x7b897a55…) → 0xA67E5855…    StakingBank.balanceOf → 0
ecrecover(0x7b897a55…) → 0xFD52b29c…    StakingBank.balanceOf → 0
emit LogMint(minter: AttackContract, blockId: 409816, staked: 8015e18, power: 0)
```

### 2. Fortress uses the oracle's value without a sanity check

```solidity
function getUmbrellaPrice(bytes32 _key) public view returns (uint256) {
    (uint256 value, uint256 timestamp) = _chain().getCurrentValue(_key);
    require(timestamp > 0, "value does not exists");
    return value;
}
```
([FortressPriceOracle.sol:3686-3690](sources/FortressPriceOracle_00fcf3/FortressPriceOracle.sol#L3686-L3690))

`getUnderlyingPrice(fFTS)` returns this number as the FTS price. There is no upper limit and no comparison with
the last price. A limit would have turned a total loss into a small one, but the forged value should never have
reached this point.

### 3. Governance made FTS usable as collateral

```solidity
function quorumVotes() public pure returns (uint) { return 400000e18; } // 400,000 = 4% of FTS
function proposalThreshold() public pure returns (uint) { return 100000e18; } // 100,000 = 1% of FTS
```
([GovernorAlpha.sol:11-14](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol#L11-L14))

These thresholds are low for a token this cheap. Proposal 11 had one action, setting the FTS collateral factor
to 70% ([output.txt:1780](output.txt)). The contract that ran it worked as written. The proposal text said "Add the
FTS token as collateral", which is a normal thing for a lending protocol to vote on.

### 4. The borrowing loop takes each market's entire cash

From the PoC ([FortressLoans_exp.sol:231-234](test/FortressLoans_exp.sol#L231-L234)):

```solidity
for (uint8 i; i < Delegators.length; i++) {
    uint256 borrowAmount = Delegators[i].getCash();   // all available cash
    Delegators[i].borrow(borrowAmount);
}
```

`borrowAllowed` values the attacker's collateral with the forged price, so every loan is approved.

---

## Root cause — why it was possible

**The oracle's signature quorum could be met without a single validator.** `Chain.submit()` compared
`requiredSignatures` with the number of signatures supplied. It never required the signers to have a stake. Anyone
could therefore write any price for any key, and every protocol that read the oracle would believe it.

Two weaker points in Fortress made the forged price profitable:

- **A cheap vote made FTS collateral.** Without Proposal 11, a false FTS price would have been useless, because FTS
  could not back a loan. Without the forged price, the proposal would have been nearly harmless: 100 FTS at the real
  price back a loan of about $3.
- **Fortress did not limit the price.** `getUmbrellaPrice` accepted a jump of about 10¹⁸ times.

Fixing the signature count alone stops this attack. No validator key was stolen, and no real signature was
replayed. No flash loan was used either.

---

## Preconditions

- A passed, queued, Timelock-mature Proposal 11 (`_setCollateralFactor(fFTS, 0.7)`). The low
  thresholds (1% to propose, 4% to pass) made this affordable.
- Four well-formed signatures from any four different addresses, in ascending order. No validator key is needed.
- The attack contract must hold a small amount of FTS to mint fFTS (100 FTS in the PoC, seeded via
  `stdstore`), and ~3.02 MAHA to open a Liquity-style `BorrowerOperations` trove used for the ARTH
  laundry leg ([FortressLoans_exp.sol:417-422](test/FortressLoans_exp.sol#L417-L422)).

---

## Attack walkthrough (with on-chain numbers from the trace)

The fork jumps across several blocks to replay the multi-tx attack as one Foundry test
([FortressLoans_exp.sol:353-464](test/FortressLoans_exp.sol#L353-L464)). All figures are taken
directly from the trace in [output.txt](output.txt); raw wei first, human approximation in
parentheses.

### Phase A — governance setup (blocks 17,490,837 → 17,577,532)

| # | Step | Governance state | Effect |
|---|------|------------------|--------|
| A1 | Attacker deploys `ProposalCreateFactory` | — | placeholder proposer contract ([output.txt:1568](output.txt)) |
| A2 | `propose([Unitroller._setCollateralFactor(fFTS, 0.7e18)], "Add the FTS token as collateral.")` → Proposal 11 created | `forVotes=0`, startBlock/endBlock set | passes `proposalThreshold` check ([output.txt:1606-1625](output.txt)) |
| A3 | Malicious voter `0x58f96A6D…` casts `castVote(11, true)` | **`forVotes = 119,774,334,170,940,063,343,039`** (~119,774 FTS) | [output.txt:1636](output.txt) |
| A4 | Attacker `castVote(11, true)` (0 votes) | forVotes unchanged | [output.txt:1649](output.txt) |
| A5 | Attacker `queue(11)` → Timelock `queueTransaction(...)` at eta `1,652,041,510` | state `Queued` | [output.txt:1658-1668](output.txt) |

### Phase B — the exploit tx (block 17,634,663, warp 1,652,042,082)

| # | Step | Key value | Effect / trace ref |
|---|------|-----------|--------------------|
| B1 | `GovernorAlpha.execute(11)` → Timelock executes `_setCollateralFactor(fFTS, 0.7e18)` | `NewCollateralFactor(old=0, new=700,000,000,000,000,000)` | fFTS market becomes 70 %-LTV collateral ([output.txt:1768-1780](output.txt)) |
| B2 | Pre-poison price still honest: `getUnderlyingPrice(fFTS)` (called inside `_setCollateralFactor`) | **`44,812,050,000,000,000`** (~$0.045/FTS) | [output.txt:1779](output.txt) |
| B3 | `Chain.submit(timestamp, root, [FTS-USD, MAHA-USD], [4e34, 4e34], 4 sigs)` | `FTS-USD = 40,000,000,000,000,000,000,000,000,000,000,000` (`4e34`); `MAHA-USD = 4e34` | four signers with a stake of 0 are accepted; `LogMint` reports `power = 0`; `fcds` overwritten ([output.txt:1797-1813](output.txt)) |
| B4 | `getUnderlyingPrice(fFTS)` re-read | **`40,000,000,000,000,000,000,000,000,000,000,000`** (`4e34`) | oracle now poisoned ([output.txt:1830](output.txt)) |
| B5 | `PriceFeed.fetchPrice()` re-read (MAHA path, used for the ARTH trove) | **`20,000,000,000,000,000,000,000,000,000,000,000`** (`2e34`) | [output.txt:1843](output.txt) |
| B6 | `Unitroller.enterMarkets([fFTS])` | `MarketEntered` | fFTS counts as collateral ([output.txt:1849-1856](output.txt)) |
| B7 | `FTS.approve(fFTS, max)` + `fFTS.mint(100 FTS)` | mints **`499,999,999,999`** fFTS (`4.999e11`) | [output.txt:1900](output.txt) |
| B8 | Borrow loop: `borrow(getCash())` on 13 markets | see table below | drains every fToken's cash |

The 13 `borrow()` calls and their drained amounts (raw wei, then human):

| Market | fToken | Borrowed (wei) | ~Human | Trace |
|---|---|---:|---:|---|
| fBNB | `0xE241…5491` | `1,224,650,634,144,094,162,737` | 1,224.65 BNB | [output.txt:1925](output.txt) |
| fUSDC | `0x3ef8…29bC` | `25,362,502,469,320,042,903,093` | 25,362.50 USDC | [output.txt:2011](output.txt) |
| fUSDT | `0x5545…f3a1` | `40,989,346,150,386,587,693,923` | 40,989.35 USDT | [output.txt:2143](output.txt) |
| fBUSD | `0x8BB0…1e29` | `418,909,951,167,111,994,488,637` | 418,909.95 BUSD | [output.txt:2289](output.txt) |
| fBTC | `0x47BA…e258` | `22,729,139,539,924,438,159` | 22,729.14 BTC (8 dec? — raw satoshis) | [output.txt:2457](output.txt) |
| fETH | `0x5F3E…5981` | `161,205,796,359,835,764,716` | 161.21 ETH | [output.txt:2647](output.txt) |
| fLTC | `0xE75b…daF3` | `584,672,766,467,400,973,125` | 5,846.73 LTC | [output.txt:2859](output.txt) |
| fXRP | `0xa7FB…54ca` | `36,106,987,338,535,091,504,008` | 36,106,987.34 XRP | [output.txt:3093](output.txt) |
| fADA | `0x4C09…1A00` | `51,898,034,974,045,581,151,666` | 518,980.35 ADA (6 dec?) | [output.txt:3349](output.txt) |
| fDAI | `0x5F30…1998` | `51,692,911,822,277,425,590,393` | 51,692.91 DAI | [output.txt:3627](output.txt) |
| fDOT | `0x8fc4…a3D1` | `581,757,123,392,380,094,778` | 58,175.71 DOT | [output.txt:3927](output.txt) |
| fBETH | `0x8ed1…e3Da` | `3,123,556,747,684,528,478` | 3.12 BETH | [output.txt:4251](output.txt) |
| fSHIB | `0x073C…2B5f` | `990,248,211,251,809,065,999,207,892` | 990,248,211,251.81 SHIB | [output.txt:4609](output.txt) |

### Phase C — laundry (same block 17,634,663)

| # | Step | Key value | Trace |
|---|------|-----------|-------|
| C1 | `BorrowerOperations.openTrove(1e18, 1e27 ARTH, 3.02e18 MAHA, …)` — mints ~`1.005e27` ARTH debt against the poisoned MAHA price | `TroveUpdated(debt=1.005e27, collateral=3.02 MAHA)` | [output.txt:4995, 5468](output.txt) |
| C2 | `ARTHUSD.deposit(1e27)` — wraps 1,000,000 ARTH into 2,000,000 ARTHUSD at the 2.0 exchange rate | mints `2e27` ARTHUSD | [output.txt:5476-5488](output.txt) |
| C3 | `Vyper1.exchange_underlying(0, 3, 5e26, …)` — swap 500,000 ARTHUSD → USDT to attacker | — | [output.txt:5505](output.txt) |
| C4 | `Vyper2.exchange_underlying(0, 3, 15e26, …)` — swap 1,500,000 ARTHUSD → USDT to attacker | — | [output.txt:5576](output.txt) |

### Phase D — cash-out (block 17,634,670)

The attack contract's `withdrawAll()` swaps each borrowed ERC-20 through PancakeSwap
(`Asset → WBNB → USDT`), swaps the raw BNB balance via `swapExactETHForTokens`, then transfers the
final USDT pile to the attacker EOA:

- `[Pass] Swap BNB->USDT, amountOut send to attacker` ([output.txt:6470](output.txt))
- `[Pass] Transfer all USDT balance to attacker` ([output.txt:6479](output.txt))

The reproduction ends with the attacker's final balance logged as
**`[End] Attacker Wallet USDT Balance: 3012459.836081971291532509`** ([output.txt:6497](output.txt)).
On mainnet this USDT was subsequently bridged through cBridge (Celer Network) and converted to
**1,048 ETH + 400,000 DAI**, matching the `@KeyInfo` total-loss figure.

---

### Profit / loss accounting (USDT, reproduction)

| Item | Amount (USDT, 18 dp) |
|---|---:|
| Attacker USDT before attack | `0.000000000000000000` ([output.txt:1565](output.txt)) |
| Drained from 13 Fortress markets (alt-coins, swapped to USDT intra-tx) | (sum of Phase B8 above, routed through PancakeSwap) |
| Plus ARTH-trove laundry leg (Vyper1 + Vyper2 → USDT) | (Phase C3+C4) |
| **Attacker USDT after attack (asserted in trace)** | **`3,012,459.836081971291532509`** ([output.txt:6497](output.txt)) |
| **Net profit (reproduction)** | **≈ 3,012,459.84 USDT** |

The PoC comment notes the on-chain mainnet equivalent was ~300K+ USDT extracted here, then
cross-chain-swapped to the headline **~$3M (1,048 ETH + 400K DAI)** figure ([FortressLoans_exp.sol:462-463](test/FortressLoans_exp.sol#L462-L463)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker EOA
    participant P as ProposalCreateFactory
    participant G as GovernorAlpha
    participant TL as Timelock
    participant U as Unitroller (Comptroller)
    participant Ch as Umbrella Chain
    participant O as FortressPriceOracle
    participant M as fToken markets (×13)
    participant R as PancakeRouter

    rect rgb(255,243,224)
    Note over A,G: Phase A - make FTS collateral
    A->>P: deploy (block 17490837)
    P->>G: propose(_setCollateralFactor(fFTS, 0.7)) -> Proposal 11
    Note over G: malicious voter 0x58f96 casts 119,774 FTS#59; forVotes < quorum in PoC, but proposal still queues
    A->>G: queue(11) -> Timelock eta
    end

    rect rgb(255,235,238)
    Note over A,M: Phase B - exploit tx (block 17634663)
    A->>G: execute(11)
    G->>TL: executeTransaction
    TL->>U: _setCollateralFactor(fFTS, 0.7e18)
    Note over U: fFTS now 70%-LTV collateral (price still ~$0.045)
    A->>Ch: submit([FTS-USD=4e34, MAHA-USD=4e34], 4 sigs)
    Note over Ch: 4 signers, each with 0 stake<br/>counted anyway, so the quorum of 4 is met
    Ch->>Ch: fcds[FTS-USD] = 4e34
    A->>O: getUnderlyingPrice(fFTS)
    O->>Ch: getCurrentValue("FTS-USD")
    Ch-->>O: 4e34
    O-->>A: 4e34  (was 4.48e16)
    A->>U: enterMarkets([fFTS])
    A->>M: mint fFTS from 100 FTS -> 499,999,999,999 fFTS
    loop 13 markets
        A->>M: borrow(getCash())
        M->>U: borrowAllowed (uses poisoned price)
        M-->>A: full cash of the market
    end
    end

    rect rgb(243,229,245)
    Note over A,R: Phase C+D - laundry & cash-out
    A->>R: swap all alt-coins Asset->WBNB->USDT
    A->>R: swapExactETHForTokens (BNB->USDT)
    A->>A: transfer USDT to attacker EOA
    Note over A: end balance 3,012,459.84 USDT -> bridged to 1,048 ETH + 400K DAI
    end
```

### State evolution of the FTS price feed

```mermaid
flowchart TD
    S0["Stage 0 - Pre-attack<br/>FortressPriceOracle.getUnderlyingPrice(fFTS)<br/>= 4.481e16 (~$0.045/FTS)<br/>fFTS NOT a collateral"]
    S1["Stage 1 - After Proposal 11 execute<br/>_setCollateralFactor(fFTS, 0.7)<br/>fFTS = 70%-LTV collateral<br/>price still honest"]
    S2["Stage 2 - After Chain.submit<br/>4 signers with no stake accepted<br/>fcds['FTS-USD'] overwritten to 4e34"]
    S3["Stage 3 - mint + borrow<br/>100 FTS -> 5e11 fFTS<br/>collateral value = 5e11 * 4e34 * 0.7 ~ 1.4e46<br/>>> total cash of all 13 markets<br/>=> borrow 100% of every market"]

    S0 -->|"GovernorAlpha.execute(11)"| S1
    S1 -->|"Chain.submit(FTS-USD=4e34, 4 sigs)"| S2
    S2 -->|"enterMarkets + mint + borrow(getCash())"| S3

    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S3 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `Chain.submit()`

```mermaid
flowchart TD
    In(["submit(FTS-USD = 4e34, 4 signatures)"]) --> Rec["recover the next signer"]
    Rec --> Bal{"does the signer<br/>have a stake?"}
    Bal -- "yes" --> Pow["add the stake to power"]
    Bal -- "no: all 4 signers" --> Skip["continue"]
    Pow --> Inc["i++"]
    Skip --> Inc
    Inc --> More{"more signatures?"}
    More -- "yes" --> Rec
    More -- "no" --> Q{"i >= 4 ?<br/>i counts every signature"}
    Q -- "yes, with 0 validators" --> W(["FTS-USD = 4e34 is accepted"])

    style Q fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

### What the forged price does to 100 FTS

```mermaid
flowchart LR
    subgraph Before["Before Chain.submit (Stage 1)"]
        B["FTS-USD in fcds = 4.481e16<br/>100 FTS collateral value<br/>~ 4.48 USD<br/>borrowing power (70% LTV) ~ 3.14 USD"]
    end
    subgraph After["After Chain.submit (Stage 2)"]
        Aa["FTS-USD in fcds = 4e34<br/>100 FTS collateral value<br/>~ 4e36 USD<br/>borrowing power (70% LTV) ~ 2.8e36 USD"]
    end
    Before -->|"4 made-up signatures;<br/>no signer has a stake"| After
    Aa -->|"borrow(getCash()) x13"| Drain(["drains every fToken market<br/>net ~3M USD"])

    style Aa fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **`proposalThreshold = 100,000e18` and `quorumVotes = 400,000e18`:** hardcoded constants
  ([GovernorAlpha.sol:11,14](sources/GovernorAlpha_e79ecd/GovernorAlpha.sol#L11-L14)). The attacker
  proposed through `ProposalCreateFactory`. The voter `0x58f96A6D…` cast 119,774 FTS in the reproduction
  ([output.txt:1636](output.txt)).
- **`700_000_000_000_000_000` (`0.7e18`) collateral factor:** the payload of Proposal 11. 70 % LTV
  is generous for a volatile governance token, but it only did damage because the price was forged.
- **`4e34` (FTS-USD) and `4e34` (MAHA-USD):** the two values written by `Chain.submit`. Any large
  number works; `4e34` is what the attacker used on mainnet and the PoC reproduces it verbatim
  (`assert(_checkpoint == 4e34)` — [FortressLoans_exp.sol:177](test/FortressLoans_exp.sol#L177)). The
  honest FTS price was `4.481e16`, so `4e34` is an ~`8.9×10¹⁷`× inflation.
- **`2e34` from `PriceFeed.fetchPrice()`:** the MAHA-USD value is also `4e34` in `Chain`, but the
  `PriceFeed` path divides the UMB MAHA price by the GMU price (`0x1e8480` = 2,000,000) and scales to
  18 decimals, yielding `2e34` ([output.txt:1832-1844](output.txt)). This powers the ARTH-trove
  laundry leg.
- **100 FTS seeded → `499,999,999,999` fFTS:** the mint exchange rate at the fork block produces
  `4.999e11` fFTS for 100 FTS ([output.txt:1900](output.txt)), asserted in the PoC
  ([FortressLoans_exp.sol:195](test/FortressLoans_exp.sol#L195)).
- **`3,020,309,536,199,074,866` MAHA (~3.02 MAHA):** seeded into the attack contract
  ([FortressLoans_exp.sol:418-421](test/FortressLoans_exp.sol#L418-L421)) to open the Liquity-style
  trove and mint ARTH for the ARTHUSD→USDT swap laundry leg.
- **Four `(v,r,s)` triples:** `requiredSignatures` is 4, so the attacker supplied exactly four. None of the
  recovered addresses has a stake ([output.txt:1797-1814](output.txt)).
- **`vm.warp(1_652_042_082)` and the `vm.roll`/`createSelectFork` block jumps:** the PoC stitches
  the multi-tx attack into one test by forking at the precise historical blocks of each step and
  warping time so `Chain.submit`'s `do not spam` guard passes
  ([FortressLoans_exp.sol:435-436](test/FortressLoans_exp.sol#L435-L436)).

---

## Remediation

1. **Count only signatures from validators.** Increase the counter after the stake check, not in the loop header.
   Umbrella shipped this fix the day after the attack.
2. **Require enough stake behind each update.** The commented-out check,
   `power * 100 / staked >= 66` ([Chain.sol:142](sources/Chain_c11b68/contracts_Chain.sol#L142)), would have rejected an
   update with `power = 0`. If a safety check is not ready, the feature that depends on it should not go live.
3. **Test the oracle with bad signers.** Submit signatures from random addresses and from a mix of validators and
   strangers, and require a revert.
4. **Limit prices in the protocol that reads them.** Fortress should have rejected a price far from the last good one
   and paused borrowing.
5. **Be careful with your own token as collateral.** Start with a low collateral factor and a supply cap, use a
   longer timelock, and set borrow caps so that one account can't empty a market.
6. **Raise the governance thresholds.** 1% to propose and 4% to pass is too little for a vote that can change
   collateral rules.

---

## Fix

**Count only signatures from staked validators toward `requiredSignatures`.** `Chain.submit()`
compared the loop index `i`, the number of signatures supplied, with `requiredSignatures`. A
signer with no stake in the StakingBank was skipped for `power` but still counted. The patch
counts only signers with a non-zero stake. Nothing else changes: same storage layout and
interface, the commented-out 66% power check stays commented out, and `FortressPriceOracle` and
`GovernorAlpha` are untouched. This is the fix Umbrella shipped the day after the attack
([phoenix commit `b771082`](https://github.com/umbrella-network/phoenix/commit/b7710825864e1ff341ad38bbe0657214fa760c93),
"fix: count signatures", v4.5.1), applied verbatim to the verified `Chain` source.

```diff
-    uint256 i = 0;
+    uint256 signatures = 0;
 
-    for (; i < _v.length; i++) {
+    for (uint256 i; i < _v.length; i++) {
       address signer = recoverSigner(affidavit, _v[i], _r[i], _s[i]);
       uint256 balance = stakingBank.balanceOf(signer);
 
       require(prevSigner < signer, "validator included more than once");
       prevSigner = signer;
       if (balance == 0) continue;
 
+      signatures++;
+
       emit LogVoter(lastBlockId + 1, signer, balance);
       power += balance; // no need for safe math, if we overflow then we will not have enough power
     }
 
-    require(i >= requiredSignatures, "not enough signatures");
+    require(signatures >= requiredSignatures, "not enough signatures");
     // we turn on power once we have proper DPoS
     // require(power * 100 / staked >= 66, "not enough power was gathered");
```

**Why it stops the exploit.** The attacker's four `(v, r, s)` triples are not validator
signatures. Each `r` and `s` is the data root with its last bytes changed, and each triple
recovers to an address with a StakingBank balance of 0 (`0x4F2a…8714`, `0x69e5…8ADb`,
`0xA67E…331D`, `0xFD52…61B3`; the original `LogMint` reports `power` = 0). The old code accepted
them because four signatures were supplied and `requiredSignatures` is 4. In the patched code
`signatures` stays 0 and `submit()` reverts with `not enough signatures`. The revert unwinds the
whole `exploit()` call, including the `FTS-USD`/`MAHA-USD` writes and the execution of
Proposal 11. FTS-USD stays at `44,812,050,000,000,000` (~$0.045), nothing is borrowed, all 13
markets keep their cash, and the attacker gets 0 USDT instead of 3,010,680.43 USDT.

**Provenance.** Umbrella's own commit (above). It does not re-enable the stake-power check that
Remediation item 2 asks for. Instead it stops unstaked signers from filling the signature
quorum, which is the flaw this attack used. The governance vote (Proposal 11) and the unlimited
`getUmbrellaPrice` read are separate weaknesses. This patch does not change them, but without a forged price, 70% LTV on fairly priced FTS gives the
attacker's 100 FTS only about $3 of borrowing power.

**Verified with Foundry.** The patched source ([patch/src/contracts/Chain.sol](patch/src/contracts/Chain.sol))
compiles with the on-chain contract's exact settings (solc 0.6.8, no optimizer; the original source
reproduces the deployed bytecode), with the immutables `stakingBank`, `requiredSignatures` and
`blocksCountOffset` carried over. It is etched over the Umbrella `Chain` at the attack block
([patch/runtime/](patch/runtime/0xc11b687cd6061a6516e23769e4657b6efa25d78e.hex)).
[test/FortressLoans_patch.sol](test/FortressLoans_patch.sol) runs the Playground's exploit
contract ([test/2022-05-FortressLoans.sol](test/2022-05-FortressLoans.sol)) against both versions.
The original `test/FortressLoans_exp.sol` cannot run offline: it forks earlier blocks that
`anvil_state.json` does not contain.

```bash
_shared/run_poc.sh 2022-05-FortressLoans_exp --match-path test/FortressLoans_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_forgedPriceDrainsMarkets` (control, original code) | PASS: FTS-USD written as `4e34`, every market drained, attacker nets 3,010,680.43 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `not enough signatures`; FTS-USD stays `44,812,050,000,000,000`, the cash of all 13 markets is unchanged, attacker USDT 0 |
| `test_patched_stakedValidatorsCanSubmit` (functionality) | PASS: 4 staked validators (`requiredSignatures` = 4) publish a new block and an FTS-USD value of 0.045 |
| `test_patched_unstakedSignerDoesNotCount` (functionality) | PASS: 3 staked signers + 1 unstaked signer revert with `not enough signatures` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Chain`. "Go to the fix" jumps to the `require` in `submit()` that
now rejects the forged block, after all four signers were skipped for having no stake.

---

## How to reproduce

The PoC runs **offline** via the shared harness, which serves the BSC fork from a local
`anvil_state.json` (the test's `createSelectFork` points at `http://127.0.0.1:8546`). No public RPC
is required.

```bash
_shared/run_poc.sh 2022-05-FortressLoans_exp --mt testExploit -vvvvv
```

- Test function: **`testExploit`** in `test/FortressLoans_exp.sol` (contract `Hacker`).
- The test stitches the multi-tx attack by forking at the precise historical blocks
  (17,490,837 / 17,490,882 / 17,570,125 / 17,570,164 / 17,577,532 / 17,634,589 / 17,634,663) and
  warping time so the Umbrella `Chain.submit` "do not spam" guard passes.
- It cheats two pre-attack transfers (3.02 MAHA and 100 FTS into the attack contract) via
  `stdstore` to keep the test self-contained ([FortressLoans_exp.sol:417-431](test/FortressLoans_exp.sol#L417-L431)).
- `foundry.toml` sets `evm_version = 'cancun'`.
- Result: `[PASS] testExploit()` with the attacker's final USDT balance logged.

Expected tail (verbatim from [output.txt](output.txt), lines 1564-1586 and the final suite line):

```
Ran 1 test for test/FortressLoans_exp.sol:Hacker
[PASS] testExploit() (gas: 14720547)
Logs:
  This reproduce shows attacker exploit Fortress Loan, cause ~3,000,000 US$ lost
  [Start] Attacker Wallet USDT Balance: 0.000000000000000000
  ...
  	[info] 13 markets ERC-20 token borrow Success
  [Pass] Attacker triggered the exploit
  	[Pass] Swap BNB->USDT, amountOut send to attacker
  	[Pass] Transfer all USDT balance to attacker
  [Pass] Attacker successfully withdrew the profit
  [Pass] Attacker destruct the Attack Contract
  [End] Attacker Wallet USDT Balance: 3012459.836081971291532509

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 317.18s (315.14s CPU time)
```

---

*Reference: PeckShield alert — https://twitter.com/PeckShieldAlert/status/1523489670323404800 ; CertiK analysis — https://www.certik.com/resources/blog/k6eZOpnK5Kdde7RfHBZgw-fortress-loans-exploit (Fortress Loans, BSC, May 2022, ~$3M).*
