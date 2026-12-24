# Venus (vTHE) Exploit — A THE Donation Inflates the Exchange Rate and Venus Lends Against It

> **Vulnerability classes:** vuln/defi/donation-attack · vuln/logic/price-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [VToken.sol](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VToken.sol)
> and [VBep20.sol](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol).

---

## Key info

| | |
|---|---|
| **Loss** | This transaction took **913,858.26 CAKE + 1,972.53 WBNB** out of Venus (≈ low-seven-figures USD at CAKE≈$1.43 / WBNB≈$661), borrowed against inflated vTHE collateral. It also borrowed **1,581,454.96 USDC**, used as fuel inside the same transaction. After the whole incident Venus was left with about **$2.15M of bad debt** ([BlockSec](https://blocksec.com/blog/venus-thena-donation-attack)). |
| **Vulnerable contract** | Venus `VBep20Delegate` (vToken implementation) — [`0x1be1CE8352328278Ac4e0488436c0f1607282550`](https://bscscan.com/address/0x1be1CE8352328278Ac4e0488436c0f1607282550#code), reached via the **vTHE** proxy [`0x86e06EAfa6A1eA631Eab51DE500E3D474933739f`](https://bscscan.com/address/0x86e06EAfa6A1eA631Eab51DE500E3D474933739f#code) |
| **Victim / pools** | Venus Core Pool lenders; markets vTHE, vUSDC `0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8`, vCAKE `0x86aC3974e2BD0d60825230fa6F355fF11409df5c`, vWBNB `0x6bCa74586218dB34cdB402295796b79663d816e9` |
| **Attacker EOA** | [`0x43C743e316F40d4511762EEdf6f6D484F67b2F82`](https://bscscan.com/address/0x43C743e316F40d4511762EEdf6f6D484F67b2F82) |
| **Attacker's main wallet** | [`0x1A35bD28EFD46CfC46c2136f878777D69ae16231`](https://bscscan.com/address/0x1A35bD28EFD46CfC46c2136f878777D69ae16231) — supplied THE over about nine months, held 84.4% of all vTHE and is the borrower in every `borrowBehalf`. The PoC calls it `VICTIM`; it is not one |
| **Attacker contract** | [`0x737bc98F1D34E19539C074B8Ad1169d5d45dA619`](https://bscscan.com/address/0x737bc98F1D34E19539C074B8Ad1169d5d45dA619) |
| **Attack tx** | [`0x4f477e941c12bbf32a58dc12db7bb0cb4d31d41ff25b2457e6af3c15d7f5663f`](https://bscscan.com/tx/0x4f477e941c12bbf32a58dc12db7bb0cb4d31d41ff25b2457e6af3c15d7f5663f) |
| **Chain / block / date** | BSC / fork at **86,731,940** (attack block 86,731,941) / March 2026 |
| **Compiler** | vToken impl Solidity **v0.8.25**, optimizer 200 runs |
| **Bug class** | Exchange-rate (collateral) inflation via direct underlying donation — `getCashPrior()` reads raw `balanceOf` — the supply cap only guards `mint`, so donated THE is not counted |

---

## TL;DR

Venus is a Compound-V2 fork. A vToken's collateral value is `vTokenBalance × exchangeRate × price × LTV`, and the
exchange rate is computed as

```
exchangeRate = (cash + totalBorrows − totalReserves) / totalSupply
```

where **`cash = IERC20(underlying).balanceOf(address(this))`** — the *raw* token balance of the vToken contract
([VBep20.sol:245-247](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L245-L247),
[VToken.sol:1853-1883](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VToken.sol#L1853-L1883)).
A direct `transfer` of THE into the vTHE contract therefore inflates `cash`, the exchange rate, and the dollar value of
**every existing vTHE holder's** balance — without minting any new vTHE.

The attacker had prepared the position long before. Its main wallet `0x1A35…6231` held **12,128,992 vTHE**, bought
and supplied over about nine months within the market's supply cap, *and had approved the attack-contract address as a
Venus delegate* (`approvedDelegates(mainWallet, attackContract) == true`). So the attack contract could call
`borrowBehalf(mainWallet, …)`: the debt goes to the main wallet and the borrowed cash to the contract
([VBep20.sol:128-131](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L128-L131)). The delegation is
plumbing between two of the attacker's own addresses, not a stolen permission.

The attacker, in one transaction:

1. **Donated THE** from six wallets (the main wallet is one of them) that had approved the attack contract as an ERC-20
   spender, sending **36,096,716 THE** straight into the vTHE contract. This lifted vTHE's THE cash from
   **11,174,449 → 47,271,165** (**4.23×**) and the exchange rate from 1.0087 to 3.5200 THE per vTHE (**3.49×**), so the
   main wallet's fixed 12.1M vTHE counted as ≈ **42.69M THE** of collateral. A plain transfer skips the supply-cap check.
2. Used the inflated collateral to **`borrowBehalf(mainWallet, 1,581,454 USDC)`**, sending the USDC to itself.
3. Re-supplied that USDC (`mint` vUSDC) and `enterMarkets`, borrowed **4,628,903 THE** from vTHE on its own account,
   and **donated the borrowed THE back into vTHE**. The borrow adds to `totalBorrows` and the
   donation restores cash, so the exchange rate rises again, to 3.8420 (**3.81×** in total).
4. Reused the still-overvalued vTHE collateral to **`borrowBehalf(mainWallet, 913,858 CAKE)`** and
   **`borrowBehalf(mainWallet, 1,972 WBNB)`**, again sending the cash to itself.

At the end the attacker contract holds **913,858 CAKE + 1,972 WBNB** of Venus liquidity. The
debt sits on the attacker's own wallet, backed by THE that could not be sold for that much, and what the liquidations
did not recover became Venus's bad debt.

---

## Background — Venus vToken accounting

Venus on BSC is a Compound-V2-style money market. Each market is a `VBep20` vToken whose underlying is an ERC-20
(THE, USDC, CAKE, WBNB…). Key mechanics relevant here:

- **Collateral valuation.** When the Comptroller checks an account's liquidity it iterates the user's markets and, for
  each, calls `vToken.getAccountSnapshot(account)` to read `(tokenBalance, borrowBalance, exchangeRate)` and multiplies
  `tokenBalance × exchangeRate × oraclePrice × LTV` into `sumCollateral`
  ([ComptrollerLens.sol:229-260](sources/ComptrollerLens_732138/contracts_Lens_ComptrollerLens.sol#L229-L260)).
- **Exchange rate** is `(cash + totalBorrows − totalReserves) / totalSupply`
  ([VToken.sol:1853-1883](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VToken.sol#L1853-L1883)).
- **`cash`** is just the live ERC-20 balance of the vToken contract
  ([VBep20.sol:245-247](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L245-L247)).
- **Delegated borrowing.** `borrowBehalf(borrower, amount)` lets an approved delegate borrow on the borrower's account,
  with the *delegate* (`msg.sender` / `payable(msg.sender)`) receiving the cash
  ([VBep20.sol:128-131](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L128-L131)).
- **Price oracle.** The THE price comes from a Venus `ResilientOracle` that aggregates Binance-oracle / Chainlink-style
  feeds (≈ **$0.2772 / THE** at the block). It is **not** AMM-spot, so the oracle was *not* manipulated — only the
  vToken's internal exchange rate was.

On-chain state at the fork block (read from the trace):

| Parameter | Value |
|---|---|
| vTHE THE cash (before) | **11,174,449.55 THE** |
| vTHE THE cash (after the 6 donations) | **47,271,165.66 THE** |
| Cash inflation | **4.23×** |
| Exchange rate, before → after the donations → after the re-donated borrow | 1.0087 → **3.5200** (3.49×) → **3.8420** (3.81×) THE per vTHE |
| Main wallet's vTHE balance (fixed) | **12,128,992.25 vTHE** |
| Main wallet's vTHE collateral (after the donations) | **≈ 42,693,733 THE** |
| THE underlying price (oracle) | $0.27723881 |
| `approvedDelegates(mainWallet, attackContract)` | **true** (set by the attacker) |

---

## The vulnerable code

### 1. `cash` is the raw `balanceOf` — donatable

```solidity
// VBep20.sol:245-247
function getCashPrior() internal view override returns (uint) {
    return IERC20(underlying).balanceOf(address(this));   // ⚠️ raw balance, no internal accounting
}
```
[VBep20.sol:245-247](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L245-L247)

### 2. Exchange rate scales linearly with `cash`

```solidity
// VToken.sol:1853-1883
function exchangeRateStoredInternal() internal view virtual returns (MathError, uint) {
    uint _totalSupply = totalSupply;
    if (_totalSupply == 0) {
        return (MathError.NO_ERROR, initialExchangeRateMantissa);
    } else {
        // exchangeRate = (totalCash + totalBorrows + flashLoanAmount - totalReserves) / totalSupply
        uint totalCash = _getCashPriorWithFlashLoan();            // ⚠️ getCashPrior() + flashLoanAmount
        ...
        (mathErr, cashPlusBorrowsMinusReserves) = addThenSubUInt(totalCash, totalBorrows, totalReserves);
        (mathErr, exchangeRate) = getExp(cashPlusBorrowsMinusReserves, _totalSupply);
        return (MathError.NO_ERROR, exchangeRate.mantissa);
    }
}
```
[VToken.sol:1853-1891](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VToken.sol#L1853-L1891)

### 3. The snapshot the Comptroller trusts for collateral

```solidity
// VToken.sol:289-306
function getAccountSnapshot(address account) external view override returns (uint, uint, uint, uint) {
    ...
    (mErr, exchangeRateMantissa) = exchangeRateStoredInternal();   // ⚠️ donation-inflated
    ...
    return (uint(Error.NO_ERROR), accountTokens[account], borrowBalance, exchangeRateMantissa);
}
```
[VToken.sol:289-306](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VToken.sol#L289-L306)

### 4. Collateral = `tokenBalance × exchangeRate × price × LTV`

```solidity
// ComptrollerLens.sol:233-260
(oErr, vars.vTokenBalance, vars.borrowBalance, vars.exchangeRateMantissa) =
    asset.getAccountSnapshot(account);
...
vars.exchangeRate     = Exp({ mantissa: vars.exchangeRateMantissa });
vars.oraclePriceMantissa = ComptrollerInterface(comptroller).oracle().getUnderlyingPrice(address(asset));
vars.tokensToDenom    = mul_(mul_(vars.weightedFactor, vars.exchangeRate), vars.oraclePrice);
// sumCollateral += tokensToDenom * vTokenBalance
vars.sumCollateral    = mul_ScalarTruncateAddUInt(vars.tokensToDenom, vars.vTokenBalance, vars.sumCollateral);
```
[ComptrollerLens.sol:233-260](sources/ComptrollerLens_732138/contracts_Lens_ComptrollerLens.sol#L233-L260)

### 5. The borrow primitive that monetizes it

```solidity
// VBep20.sol:128-131
function borrowBehalf(address borrower, uint borrowAmount) external returns (uint) {
    require(comptroller.approvedDelegates(borrower, msg.sender), "not an approved delegate");
    return borrowInternal(borrower, payable(msg.sender), borrowAmount);   // ⚠️ cash goes to msg.sender
}
```
[VBep20.sol:128-131](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L128-L131)

---

## Root cause — why it was possible

One protocol flaw makes the loss possible; the second point is only how the attacker used it.

1. **Donation-inflatable exchange rate.**
   Because `getCashPrior()` returns the raw `balanceOf` of the vToken
   ([VBep20.sol:245-247](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L245-L247)), anyone can
   push the exchange rate up by simply `transfer`-ing underlying into the contract. The exchange rate is then used by
   `getAccountSnapshot` → `ComptrollerLens` to value **all existing depositors'** collateral
   ([ComptrollerLens.sol:257-260](sources/ComptrollerLens_732138/contracts_Lens_ComptrollerLens.sol#L257-L260)).
   The main wallet's fixed **12.1M vTHE** balance was thus revalued from 12.23M THE to **≈ 42.69M THE** of collateral,
   purely by a donation. The market's supply cap did not help: it is checked in `mintAllowed()`, and a transfer never
   calls it. This is the well-known Compound-fork "exchange rate / first-depositor donation" hazard,
   here weaponized at scale against a *whole pool's* worth of liquidity rather than a single share.

   Note the donation is *amplified* by the THE that was itself borrowed out of the same pool and re-donated (step 3),
   and the pool was thin to begin with — the 4.23× cash blow-up is large precisely because vTHE held relatively little
   underlying.

2. **`borrowBehalf` as plumbing.** The main wallet and five other wallets had approved the future attack-contract address
   as an ERC-20 `spender` for THE, and the main wallet had also approved it as a Venus borrow delegate. The contract was
   then deployed at that address (the PoC reproduces this with `vm.etch`). `borrowBehalf` worked as designed: it checks
   the delegate approval and lends against the borrower's collateral
   ([VBep20.sol:128-131](sources/VBep20Delegate_1be1CE/contracts_Tokens_VTokens_VBep20.sol#L128-L131)). The same loan
   could have been taken with a plain `borrow()` from the main wallet. BlockSec lists the main wallet, the attack EOA and
   the attack contract together as attacker addresses, all funded from one Tornado Cash source.

In this transaction the oracle was *not* manipulated — the THE/USD price stayed at ≈$0.277 throughout (the trace shows the
ResilientOracle returning the same `0x…3d8f33a94008400` price before and after). This step lives entirely in the
vToken's internal share accounting. In later transactions the attacker also bought THE on the market with borrowed
funds, which pushed the price up.

---

## Preconditions

- An account with a large vTHE collateral position that has **`enterMarkets`-ed vTHE**. The attacker built its own, up to
  84.4% of all vTHE, and approved the attack contract as its Venus delegate (`updateDelegate`).
- The vTHE market uses `balanceOf`-based cash (it does — standard Venus/Compound accounting), so a direct donation
  moves the exchange rate.
- Enough THE to donate: 36.1M THE, collected beforehand in six wallets. This is real capital, and the attacker gave it
  up: BlockSec counts $9.92M put into THE overall. Inside the transaction no flash loan is needed (the USDC borrowed in step 2 is recycled as
  collateral to enable the THE self-borrow in step 3).

---

## Attack walkthrough (with on-chain numbers from the trace)

All figures are taken directly from the `Transfer` / `Borrow` / `AccrueInterest` events and `balanceOf` reads in
[output.txt](output.txt). The attack body is
[`VenusVtheBorrowBehalfRuntime.attack()`](test/Venus_THE_exp.sol#L174-L191).

| # | Step | Trace | Effect |
|---|------|-------|--------|
| 0 | **Initial** vTHE cash | THE.balanceOf(vTHE) = **11,174,449.55 THE** | The attacker's main wallet holds 12,128,992 vTHE. |
| 1a | `transferFrom(0xf052…58AA → vTHE, 13,223,597.90 THE)` | [L1610](output.txt#L1610) | Donor wallet #0's approved THE goes into vTHE. |
| 1b | `transferFrom(0x89E3…dDB6 → vTHE, 9,474,403.03 THE)` | [L1616](output.txt#L1616) | Donor #1. |
| 1c | `transferFrom(0xbb37…ef87 → vTHE, 7,532,701.86 THE)` | [L1622](output.txt#L1622) | Donor #2. |
| 1d | `transferFrom(0x564A…4591 → vTHE, 3,915,245.26 THE)` | [L1628](output.txt#L1628) | Donor #3. |
| 1e | `transferFrom(mainWallet → vTHE, 697,951.34 THE)` | [L1634](output.txt#L1634) | Donor #4 (the attacker's main wallet). |
| 1f | `transferFrom(0x16f0…bF07 → vTHE, 1,252,816.73 THE)` | [L1640](output.txt#L1640) | Donor #5. **Sum = 36,096,716.11 THE donated.** |
| 1g | vTHE cash now | THE.balanceOf(vTHE) = **47,271,165.66 THE** | **Cash up 4.23×, exchange rate up 3.49×** (1.0087 → 3.5200); the main wallet's 12.1M vTHE ≈ **42.69M THE** of collateral. |
| 2 | `vUSDC.borrowBehalf(mainWallet, 1,581,454.96 USDC)` → attacker | [L1646](output.txt#L1646), `Borrow` [L2021](output.txt#L2021) | Debt goes to the **main wallet**, cash to the attack contract. `approvedDelegates(mainWallet, attackContract)=true` checked at [L1648](output.txt#L1648). |
| 3a | `USDC.approve(vUSDC)` + `vUSDC.mint(1,581,454.96)` | [L2041](output.txt#L2041), [L2048](output.txt#L2048) | The contract re-supplies the borrowed USDC, gets 6.00e15 vUSDC. |
| 3b | `enterMarkets([vUSDC])` | [L2119](output.txt#L2119) | The contract now has its own collateral. |
| 3c | `vTHE.borrow(4,628,903.90 THE)` → attacker | [L2130](output.txt#L2130), `Borrow` [L2405](output.txt#L2405) | Attacker borrows THE on its own account against the vUSDC collateral. |
| 3d | `THE.transfer(vTHE, 4,628,903.90)` | [L2425](output.txt#L2425) | Re-donates the borrowed THE into vTHE; the exchange rate rises to 3.8420 (3.81× the start). |
| 4a | `vCAKE.borrowBehalf(mainWallet, 913,858.26 CAKE)` → attacker | [L2431](output.txt#L2431), `CAKE.transfer` [L2785](output.txt#L2785), `Borrow` [L2791](output.txt#L2791) | Debt to the main wallet; cash to the attack contract. |
| 4b | `vWBNB.borrowBehalf(mainWallet, 1,972.53 WBNB)` → attacker | [L2811](output.txt#L2811), `WBNB.transfer` [L3230](output.txt#L3230), `Borrow` [L3236](output.txt#L3236) | Debt to the main wallet; cash to the attack contract. |
| 5 | **Final attacker balances** | CAKE = **913,858.26**, WBNB = **1,972.53** | Venus liquidity kept by the attack contract. |

### Profit / loss accounting

| Party | Asset | Amount | Note |
|---|---|---:|---|
| **Attack contract gains** | CAKE | **+913,858.263360521396654198** | borrowed on the main wallet's account, kept by the attack contract |
| **Attack contract gains** | WBNB | **+1,972.530910582753621682** | borrowed on the main wallet's account, kept by the attack contract |
| Attacker (intermediate) | USDC | 1,581,454.96 borrowed → recycled into vUSDC | net-zero for the contract; the debt stays on the main wallet |
| **Main wallet debt created** | USDC | 1,581,454.956604046563770845 | from `Borrow` event L2021 |
| **Main wallet debt created** | CAKE | +913,858.26 (debt 902,984.70 → 1,816,843.20) | from `borrowBalanceStored` deltas |
| **Main wallet debt created** | WBNB | +1,972.53 | from `borrowBalanceStored` deltas |
| Six donor wallets | THE | −36,096,716.11 | the donations in step 1, the attacker's cost |
| vTHE pool cash | THE | 11,174,449.55 → 47,271,165.66 | the inflated cash backing the bad debt |

The PoC asserts each of these exactly (`assertEq` on CAKE/WBNB, `assertGe` on the borrower's debt deltas, `assertEq` on the
36,096,716 THE donated): all pass.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract<br/>(pre-approved address)"
    participant THE as "THE token"
    participant VTHE as "vTHE (collateral)"
    participant VUSDC as "vUSDC"
    participant VCAKE as "vCAKE"
    participant VWBNB as "vWBNB"
    participant V as "Attacker main wallet 0x1A35…6231"

    Note over VTHE: cash = 11,174,449 THE<br/>main wallet holds 12,128,992 vTHE

    rect rgb(255,243,224)
    Note over A,VTHE: Step 1 — inflate the exchange rate by donating THE
    A->>THE: transferFrom(6 donor wallets → vTHE, 36,096,716 THE)
    Note over VTHE: cash = 47,271,165 THE<br/>exchangeRate 1.0087 → 3.5200<br/>main wallet collateral ≈ 42.69M THE
    end

    rect rgb(255,235,238)
    Note over A,V: Step 2 — borrow USDC on the main wallet's account
    A->>VUSDC: borrowBehalf(mainWallet, 1,581,454 USDC)
    VUSDC->>VUSDC: approvedDelegates(mainWallet, A) == true ✔
    VUSDC-->>A: 1,581,454 USDC (cash to delegate)
    Note over V: + 1,581,454 USDC debt
    end

    rect rgb(227,242,253)
    Note over A,VTHE: Step 3 — self-borrow THE and re-donate to keep cash high
    A->>VUSDC: approve + mint(1,581,454 USDC), enterMarkets
    A->>VTHE: borrow(4,628,903 THE) on attacker's own account
    A->>VTHE: transfer(4,628,903 THE) back into vTHE
    end

    rect rgb(243,229,245)
    Note over A,V: Step 4 — borrow CAKE & WBNB on the main wallet's account
    A->>VCAKE: borrowBehalf(mainWallet, 913,858 CAKE)
    VCAKE-->>A: 913,858 CAKE
    A->>VWBNB: borrowBehalf(mainWallet, 1,972 WBNB)
    VWBNB-->>A: 1,972 WBNB
    Note over V: + 913,858 CAKE debt + 1,972 WBNB debt
    end

    Note over A: Holds 913,858 CAKE + 1,972 WBNB
```

### Collateral / exchange-rate inflation

```mermaid
flowchart TD
    S0["Stage 0 · Initial<br/>vTHE cash = 11,174,449 THE<br/>main wallet 12,128,992 vTHE<br/>exchangeRate = 1.0087"]
    S1["Stage 1 · After 36.1M THE donated<br/>vTHE cash = 47,271,165 THE<br/>exchangeRate = 3.5200<br/>main wallet collateral ≈ 42.69M THE"]
    S2["Stage 2 · borrowBehalf(mainWallet, USDC)<br/>main wallet debt +1,581,454 USDC<br/>cash to attacker"]
    S3["Stage 3 · self-borrow 4.63M THE + re-donate<br/>exchangeRate = 3.8420"]
    S4["Stage 4 · borrowBehalf(mainWallet, CAKE/WBNB)<br/>main wallet debt +913,858 CAKE +1,972 WBNB<br/>cash to attacker"]

    S0 -->|"transfer underlying into vTHE<br/>(getCashPrior = balanceOf)"| S1
    S1 -->|"inflated collateral passes<br/>getHypotheticalAccountLiquidity"| S2
    S2 -->|"recycle USDC as own collateral"| S3
    S3 -->|"reuse the overvalued vTHE"| S4

    style S1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S4 fill:#c8e6c9,stroke:#2e7d32
```

### Why the donation becomes free borrowing power

```mermaid
flowchart LR
    subgraph Before["Before donation"]
        B["cash = 11,174,449 THE<br/>totalSupply fixed<br/>exchangeRate = 1.0087<br/>collateral = 12.1M vTHE ≈ 12.23M THE"]
    end
    subgraph After["After 36.1M THE donated"]
        A["cash = 47,271,165 THE<br/>totalSupply UNCHANGED<br/>exchangeRate = 3.5200<br/>collateral = 12.1M vTHE ≈ 42.69M THE"]
    end
    Before -->|"_burn-free donation:<br/>transfer in, no mint"| After
    A -->|"borrowBehalf(mainWallet, …)"| Drain(["Attacker borrows CAKE/WBNB<br/>against value the supply cap never saw"])

    style A fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **`THE_DONATION_TOTAL = 36,096,716.11 THE`** — the exact sum pulled from the six donor wallets; donated to push
  vTHE cash from 11.17M → 47.27M (`assertEq` in the PoC at [test/Venus_THE_exp.sol#L152](test/Venus_THE_exp.sol#L152)).
- **`USDC_BORROW_AMOUNT = 1,581,454.96`** — borrowed against the main wallet's inflated collateral;
  recycled into vUSDC so the attacker can self-borrow THE.
- **`THE_SELF_BORROW_AMOUNT = 4,628,903.90`** — THE the attacker borrows on its *own* account (now collateralized by the
  recycled USDC) and immediately re-donates into vTHE, which lifts the exchange rate from 3.5200 to 3.8420 before the CAKE/WBNB liquidity checks.
- **`CAKE_BORROW_AMOUNT = 913,858.26` / `WBNB_BORROW_AMOUNT = 1,972.53`** — borrowed against the
  main wallet's overvalued vTHE and kept. These are the attacker contract's exact end balances
  (`assertEq` at [test/Venus_THE_exp.sol#L135-L136](test/Venus_THE_exp.sol#L135-L136)).

---

## Remediation

1. **Do not derive the exchange rate from raw `balanceOf`.** Track the underlying via an internal accounting variable
   (`internalCash`) updated only on `mint`/`redeem`/`borrow`/`repay`/`_addReserves`, so unsolicited `transfer`
   donations cannot move the exchange rate. (This is the same fix pattern modern Compound forks adopt against the
   donation/first-depositor inflation class.)
2. **Bound exchange-rate movement.** Reject collateral-valuation snapshots when the exchange rate has jumped beyond a
   small per-block delta; a 3.49× exchange-rate change in one transaction is a red flag.
3. **Count donated tokens against the supply cap.** The cap only looked at `mint`. Whatever the exchange rate treats as
   supplied must also be what the cap limits.
4. **Limit collateral by market depth** on thin markets like vTHE, where the underlying held is small
   relative to a whale depositor's position, magnifying any donation's effect on the exchange rate.

---

## Fix

**Track vToken cash internally instead of reading the raw token balance.** `getCashPrior()` now
returns a stored `internalCash` that only `doTransferIn` (mint, repay) and `doTransferOut`
(redeem, borrow) change, instead of `IERC20(underlying).balanceOf(address(this))`. The new
variable takes the first slot of the existing storage gap (`__gap` shrinks from 46 to 45), so no
existing slot moves; the only interface additions are the `internalCash()` getter and the admin
migration function `sweepTokenAndSync()`. This is the fix Venus shipped after the incident
([PR #664](https://github.com/VenusProtocol/venus-protocol/pull/664), VIP 600 on BNB Chain),
applied verbatim to the verified `VBep20Delegate`.

```diff
     function doTransferIn(address from, uint256 amount) internal virtual override returns (uint256) {
         IERC20 token = IERC20(underlying);
         uint256 balanceBefore = token.balanceOf(address(this));
         token.safeTransferFrom(from, address(this), amount);
         uint256 balanceAfter = token.balanceOf(address(this));
+        uint256 actualAmount = balanceAfter - balanceBefore;
+        internalCash += actualAmount;
         // Return the amount that was *actually* transferred
-        return balanceAfter - balanceBefore;
+        return actualAmount;
     }
 
     function doTransferOut(address payable to, uint256 amount) internal virtual override {
+        internalCash -= amount;
         IERC20 token = IERC20(underlying);
         token.safeTransfer(to, amount);
     }
 
     function getCashPrior() internal view override returns (uint) {
-        return IERC20(underlying).balanceOf(address(this));
+        return internalCash;
+    }
+
+    function sweepTokenAndSync(uint256 transferAmount) external {
+        require(msg.sender == admin);
+
+        if (transferAmount > 0) {
+            IERC20(underlying).safeTransfer(msg.sender, transferAmount);
+            emit TokenSwept(msg.sender, transferAmount);
+        }
+
+        uint256 oldInternalCash = internalCash;
+        internalCash = IERC20(underlying).balanceOf(address(this));
+        emit CashSynced(oldInternalCash, internalCash);
     }
```

```diff
     uint256 public flashLoanAmount;
 
+    uint256 public internalCash;
+
-    uint256[46] private __gap;
+    uint256[45] private __gap;
```

(NatSpec comment changes and the two new event declarations, `CashSynced` and `TokenSwept`, are
left out above; the full diff is [patch/fix.diff](patch/fix.diff).)

**Why it stops the exploit.** The attack's first step sends 36,096,716 THE straight to vTHE with
`transferFrom`. On the original code that raises vTHE's cash from 11.17M to 47.27M THE and its
exchange rate about 3.5x (3.8x after the later re-donation), so the account's 12,128,992 vTHE back the USDC, CAKE and WBNB borrows.
With the fix no vToken function runs during the donation, so `internalCash` and the exchange rate
stay where they were (1.0087 THE per vTHE; 12.23M THE of collateral). The first
`vUSDC.borrowBehalf(…, 1,581,455 USDC)` then fails the Comptroller's liquidity check with a
shortfall of about $1.07M, `borrowFresh()` reverts with `"math error"`, and the whole transaction
unwinds: no USDC, CAKE or WBNB is borrowed and no debt is added. `borrowBehalf` itself is
unchanged; it only reaches what the account's real collateral covers.

**Provenance.** Venus's [post-mortem](https://community.venus.io/t/the-market-incident-post-mortem/5712)
gives the cause as donations raising the vTHE balance (and so the exchange rate) without passing
the supply-cap check in `mintAllowed()`, and the
[patch thread](https://community.venus.io/t/multi-chain-patch-fix-for-the-market-donation-attack/5718)
describes the internal-cash fix. The patch takes the code changes of PR #664 (merge commit
`7c95843`) to `VBep20.sol` and `VTokenInterfaces.sol` as they are, except for the PR's deletion of
one blank line between imports, which is left out to keep line numbers stable. After the upgrade
`internalCash` is 0 until the admin calls `sweepTokenAndSync(0)`, which sets it to the market's
underlying balance; the PR documents this step as mandatory. The forge test runs that admin call
on vTHE, vUSDC, vCAKE and vWBNB (all four delegate to this implementation). The Playground cannot
run it, so its Patched mode writes the result directly: slot 26 of each market = its underlying
balance at the fork block. The post-mortem
calls `0x1A35…6231` the "primary attacker address", and
[BlockSec](https://blocksec.com/blog/venus-thena-donation-attack) lists it as the attacker's wallet.

**Verified with Foundry.** The patched sources
([patch/src/contracts/Tokens/VTokens/VBep20.sol](patch/src/contracts/Tokens/VTokens/VBep20.sol),
[patch/src/contracts/Tokens/VTokens/VTokenInterfaces.sol](patch/src/contracts/Tokens/VTokens/VTokenInterfaces.sol))
are compiled with the on-chain implementation's exact compiler settings and etched over
`VBep20Delegate` at the fork block
([patch/runtime/](patch/runtime/0x1be1ce8352328278ac4e0488436c0f1607282550.hex)).
[test/Venus_THE_patch.sol](test/Venus_THE_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2026-03-Venus_THE_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitBorrowsOntoVictim` (control, original code) | PASS: attack contract ends with 913,858.26 CAKE + 1,972.53 WBNB; vTHE exchange rate 1.0087e28 → 3.8420e28 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `math error`; attack contract holds 0 CAKE / 0 WBNB; the account's USDC/CAKE/WBNB debt and the THE/CAKE/WBNB held by vTHE/vCAKE/vWBNB are unchanged |
| `test_patched_donationDoesNotMoveExchangeRate` | PASS: a 36,096,716 THE transfer into vTHE leaves its exchange rate (1.0087e28) and `getCash()` unchanged |
| `test_patched_supplyAndBorrowStillWork` (functionality) | PASS: USDC supply and borrow work; a second supplier gets 379,425.72 vUSDC worth his 10,000 USDC; `internalCash` follows every transfer and equals the real balance |
| `test_patched_migrationState` | PASS: `sweepTokenAndSync(0)` writes exactly the slot-26 values the Playground uses |

The PoC's own `testTraceDrivenPoC` fails on this fork state before and after the patch (its first
assertion expects no code at the attack-contract address, but `anvil_state.json` holds a 1-byte
`0x00` there); the control test above runs the same attack contract instead.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vTokens. "Go to the fix" jumps to `getCashPrior()` returning
`internalCash` while the Comptroller values the account's vTHE.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several unrelated PoCs that
fail to compile together under one `forge test` build):

```bash
_shared/run_poc.sh 2026-03-Venus_THE_exp -vvvvv
```

- **RPC:** a **BSC archive** endpoint is required — the PoC hard-codes `https://bsc-mainnet.public.blastapi.io` inside
  `vm.createSelectFork(...)` and forks at block **86,731,940**. Most public BSC RPCs prune that depth and fail with
  `header not found` / `missing trie node`.
- The historical attack contract is reconstructed with `vm.etch` onto the real attacker address `0x737bc9…dA619` so the
  pre-existing `approvedDelegates` / allowances resolve exactly as on-chain.
- **Result:** `[PASS] testTraceDrivenPoC()` with the attacker ending up holding **913,858.26 CAKE** and
  **1,972.53 WBNB**.

Expected tail:

```
[PASS] testTraceDrivenPoC() (gas: 4174501)
Logs:
  attack contract CAKE profit: 913858.263360521396654198
  attack contract WBNB profit: 1972.530910582753621682

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Vulnerable contract: Venus `VBep20Delegate` `0x1be1CE8352328278Ac4e0488436c0f1607282550` (vTHE proxy
`0x86e06EAfa6A1eA631Eab51DE500E3D474933739f`), BSC. Class: exchange-rate inflation via donatable `balanceOf` cash,
with donated THE bypassing the supply cap.*
