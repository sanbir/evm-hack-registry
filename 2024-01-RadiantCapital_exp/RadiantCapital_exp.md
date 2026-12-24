# Radiant Capital Exploit — A Withdrawal Worth 1.5 Shares Burned Only 1 in an Empty Market

> **Vulnerability classes:** vuln/arithmetic/rounding-direction · vuln/arithmetic/rounding · vuln/logic/price-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace:
> [output.txt](output.txt). The vulnerable contracts on disk are the
> [Radiant LendingPool proxy](sources/InitializableImmutableAdminUpgradeabilityProxy_F4B148/) and the
> [rUSDCn aToken proxy](sources/InitializableImmutableAdminUpgradeabilityProxy_3a2d44/); the manipulated
> index/share math lives in the Aave fork's implementations they delegate to (see *The vulnerable code*).

---

## Key info

| | |
|---|---|
| **Loss** | ~$4.5M in all transactions of the incident. This transaction: a loan of **90.69 WETH** that will never be repaid; **90.055 WETH** of it is profit |
| **Vulnerable contract** | `rUSDCn`, the share token of the market — [`0x3a2d44e354f2d88EF6DA7A5A4646fd70182A7F55`](https://arbiscan.io/address/0x3a2d44e354f2d88EF6DA7A5A4646fd70182A7F55), with the `AToken` code at `0xc0249d743a17ed44b4f9ee611b51d26ab2e26444` |
| **Lending pool** | [`0xF4B1486DD74D07706052A33d31d7c0AAFD0659E1`](https://arbiscan.io/address/0xF4B1486DD74D07706052A33d31d7c0AAFD0659E1), with the `LendingPool` code at `0xd1b589c00c940c4c3f7b25e53c8d921c44ef9140` |
| **Victim** | The WETH market, which gave the loan. The attacker used the new and still empty USDC market to cheat it |
| **Attacker EOA** | [`0x826d5f4d8084980366f975e10db6c4cf1f9dde6d`](https://arbiscan.io/address/0x826d5f4d8084980366f975e10db6c4cf1f9dde6d) |
| **Attacker contract** | [`0x39519c027b503f40867548fb0c890b11728faa8f`](https://arbiscan.io/address/0x39519c027b503f40867548fb0c890b11728faa8f) |
| **Attack tx** | [`0x1ce7e9a9e3b6dd3293c9067221ac3260858ce119ecb7ca860eac28b2474c7c9b`](https://explorer.phalcon.xyz/tx/arbitrum/0x1ce7e9a9e3b6dd3293c9067221ac3260858ce119ecb7ca860eac28b2474c7c9b) |
| **Chain / block / date** | Arbitrum / fork at **166,405,686** / **2024-01-02** |
| **Compiler** | Pool/aToken: Solidity **v0.8.12** (optimizer, 1000 runs); USDC: v0.6.12 |
| **Bug class** | `AToken.burn()` rounds the number of burned shares to the **nearest** number instead of up. In an empty market, one share can be worth 271,800 USDC |

---

## TL;DR

Radiant is a copy of the lending protocol **Aave V2**. If you deposit USDC, you get shares. If you withdraw USDC, shares are burned. The number of
burned shares is **rounded to the nearest whole number**: 1.49 becomes 1.

Normally one share is worth a tiny fraction of a cent. In a new, empty market the attacker made one share worth **271,800 USDC**:

1. They deposit 2,000,000 USDC and withdraw all but **one share** ([output.txt:461](output.txt)).
2. They take 151 flash loans from this market. Each one pays a fee of 1,800 USDC to all shareholders, and there is only one share. Now it is worth
   151 × 1,800 = 271,800 USDC ([output.txt:11008](output.txt)).
3. They borrow **90.69 WETH** against this share ([output.txt:11244](output.txt)). So far, the loan is fairly covered: the USDC is really in the market.
4. A helper contract deposits 2 shares' worth and withdraws 1.5 shares' worth. Only **1** share is burned ([output.txt:11521](output.txt)). It
   repeats this 19 times, until the USDC market is empty.
5. So the attacker has all their USDC back. Their first share still counts as 271,800 USDC of collateral, but nothing is behind it. They keep the WETH.

After the flash loan fee, **90.055 WETH** is left.

---

## Background — how an Aave V2 fork counts deposits

(Radiant is based on Aave **V2**. Version 3 works in the same way at this point.)

Each market has a number, the `liquidityIndex`. It says how much one share is worth:

- `shares = amount ÷ index`
- `amount = shares × index`

The index starts at 1 and grows slowly, because borrowers pay interest. Fees from flash loans are added to it as well: each fee is divided by the number of
shares.

The contracts store the index with 27 decimal places (`1e27` means 1). USDC has 6 decimal places, so at index 1 a share is worth 0.000001 USDC. A rounding error of half
a share isn't a problem then.

| USDC market | Before the attack | After 151 flash loans |
|---|---:|---:|
| Shares | 0 | **1** |
| Index | 1 | 271,800,000,001 |
| Value of one share | 0.000001 USDC | **271,800 USDC** |
| Rounding error of half a share | 0.0000005 USDC | **135,900 USDC** |

---

## The vulnerable code

The verified source of the share token isn't in the `sources/` folder, which has only the proxies. The patch folder contains it, and the original lines are visible in
[patch/fix.diff](patch/fix.diff).

### 1. The aToken mints/burns scaled shares with index-dependent rounding

```solidity
function burn(address user, address receiverOfUnderlying, uint256 amount, uint256 index) external override onlyLendingPool {
    uint256 amountScaled = amount.rayDiv(index);                         // ⚠️ 1.4999… shares become 1
    require(amountScaled != 0, Errors.CT_INVALID_BURN_AMOUNT);
    _burn(user, amountScaled);

    IERC20(_underlyingAsset).safeTransfer(receiverOfUnderlying, amount);  // the full amount is paid
    ...
```

### 2. `rayDiv` rounds to the nearest number

```solidity
function rayDiv(uint256 a, uint256 b) internal pure returns (uint256) {
    uint256 halfB = b / 2;
    ...
    return (a * RAY + halfB) / b;     // adds one half before it cuts off the decimals
}
```
([WadRayMath.sol:103-110](patch/src/contracts/lending/libraries/math/WadRayMath.sol#L103-L110))

`mint()` uses the same function. So a deposit of just over half a share would also give a whole share. The attacker didn't use this side.

### 3. The pool credits flash-loan premiums into the index

Each flash loan of 2,000,000 USDC costs 1,800 USDC (0.09%). With one share in the market, the whole fee goes to this share. The trace shows the
index after each loan: `1.8e36`, `3.6e36`, `5.4e36`, … up to `2.718e38` ([output.txt:508](output.txt), [:578](output.txt), [:11008](output.txt)).

---

## Root cause

**When somebody withdraws, the burned shares must be worth at least as much as the money that leaves.** Rounding to the nearest number breaks this rule
in half of all cases. The user can choose the amount, so they choose the best case: just under 1.5 shares.

The high index makes this error large. It is a precondition, but not a theft by itself:

- To raise the index, the attacker **paid** the fees: 271,800 USDC. The money was in the market, and the share was really worth that much.
- Without step 4 they would have a normal loan with good collateral. They would have to leave 2,271,800 USDC behind for 90.69 WETH (about $209,000).

The rounding error gives them this USDC back without burning the share that covers the loan.

An empty market is dangerous for a second reason: only there can a single person own all shares and reduce them to one.

---

## Preconditions

- **A new market without deposits.** Radiant had just added this USDC market.
- **It already counts as collateral** for loans in other markets.
- **Its flash loan fees go into the index.**
- **Money for a moment:** 3,000,000 USDC from an Aave flash loan.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | Amount |
|---|---|---|---:|
| 1 | Flash loan from Aave | [:46](output.txt) | 3,000,000 USDC |
| 2 | Deposit in the empty market | [:238](output.txt) | 2,000,000 USDC |
| 3 | First flash loan from Radiant. During this loan: send 2,000,000 USDC to the market as a gift, then withdraw all but one share | [:250-461](output.txt) | 1 share is left |
| 4 | 150 more flash loans | [:529-11018](output.txt) | 1,800 USDC fee each |
| 5 | Borrow WETH against the one share | [:11206-11244](output.txt) | **90.69 WETH** |
| 6 | Helper: 19 rounds of deposit and withdrawal | [:11275-18266](output.txt) | +2,271,800 USDC |
| 7 | Change a little WETH for the Aave fee | [:18303-18359](output.txt) | 0.635 WETH → 1,500 USDC |
| 8 | Repay Aave | [:18397](output.txt) | 3,001,500 USDC |

### The rounding gap, made concrete

One share is worth 271,800 USDC. The rounds of step 6 look like this:

| Round | Deposit | Shares received | Withdrawal | In shares | Burned | Shares left |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 543,600 | 2 | 407,700 | 1.4999… | **1** | 1 |
| 2 to 18 | 271,800 each | 1 | 407,700 each | 1.4999… | **1** | 1 |
| 19 | 271,800 | 1 | 369,200 (all that is left) | 1.36 | **1** | 1 |

From round 2 on, each round costs 271,800 USDC and returns 407,700 USDC. Together the helper pays in 5,436,000 USDC and takes out 7,707,800 USDC. The difference is
2,271,800 USDC. This is **exactly what the attacker had put into the market**: 2,000,000 USDC as a gift and 271,800 USDC in fees.

So no other USDC depositor lost money here, because there were none. The loss is in the WETH market.

### Profit / loss accounting

| Item | WETH | USDC |
|---|---:|---:|
| Gift and fees for the empty market | | −2,271,800 |
| Taken back through the rounding error | | +2,271,800 |
| Loan, never repaid | +90.6907 | |
| Fee of the Aave flash loan | −0.6353 | |
| **Profit** | **+90.0554** | **0** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant H as Helper contract
    participant U as USDC market (empty)
    participant W as WETH market

    A->>U: deposit 2,000,000 USDC
    A->>U: leave 1 share, the USDC stays as a gift
    loop 151 flash loans
        A->>U: pay a fee of 1,800 USDC
    end
    Note over U: 1 share = 271,800 USDC
    A->>W: borrow against this share
    W-->>A: 90.69 WETH
    loop 19 rounds
        H->>U: deposit, own 2 shares
        H->>U: withdraw 407,700 USDC (1.4999 shares)
        Note over U: burns only 1 share
    end
    Note over U: 0 USDC left, but the share<br/>of the attacker still counts
    A->>A: keep 90.055 WETH
```

### Reserve `liquidityIndex` evolution

```mermaid
flowchart LR
    I0["Many shares<br/>1 share = 0.000001 USDC"] --> I1["1 share is left"]
    I1 --> I2["Fee 1<br/>1 share = 1,800 USDC"]
    I2 --> I3["Fee 2<br/>1 share = 3,600 USDC"]
    I3 --> I4["Fee 151<br/>1 share = 271,800 USDC"]
    style I4 fill:#fff3e0,stroke:#ef6c00
```

### Why the rounding becomes profitable

```mermaid
flowchart TD
    W["Withdraw 407,700 USDC<br/>= 1.4999 shares"] --> R{{"Round which way?"}}
    R -- "nearest (the bug)" --> B1["Burn 1 share,<br/>worth 271,800 USDC"]
    B1 --> G(["135,900 USDC too much is paid out"])
    R -- "up (the fix)" --> B2["Burn 2 shares,<br/>worth 543,600 USDC"]
    B2 --> S(["The user can't win anything"])
    style B1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#ffcdd2,stroke:#c62828
    style B2 fill:#c8e6c9,stroke:#2e7d32
    style S fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Round against the user.** Round up when shares are burned and down when they are created. This is the fix below.
2. **Never open an empty market.** Deposit a small amount first and never withdraw it. Then nobody can reduce the market to one share.
3. **Activate a market last.** First add the deposits, then allow loans and collateral.
4. **Limit how much the index can grow** in one transaction. A factor of 271 billion is never normal.

---

## Fix

**Round aToken shares in the pool's favour: mint rounds down, burn rounds up.** `AToken.mint` now
converts a deposit into shares with `rayDivFloor` and `AToken.burn` converts a withdrawal with
`rayDivCeil` (capped at the user's own shares), instead of the half-up `rayDiv` in both. The two
helpers are added to the AToken's `WadRayMath`; storage layout, the external interface and the pool
are unchanged.

```diff
 	) external override onlyLendingPool {
-		uint256 amountScaled = amount.rayDiv(index);
+		uint256 amountScaled = amount.rayDivCeil(index); // round up: burn at least `amount` worth of shares
+		// a full withdrawal (amount == balanceOf, which rounds half up) burns exactly the user's shares
+		uint256 scaledBalance = super.balanceOf(user);
+		if (amountScaled > scaledBalance) amountScaled = scaledBalance;
 		require(amountScaled != 0, Errors.CT_INVALID_BURN_AMOUNT);
 		_burn(user, amountScaled);
 
 	function mint(address user, uint256 amount, uint256 index) external override onlyLendingPool returns (bool) {
 		uint256 previousBalance = super.balanceOf(user);
 
-		uint256 amountScaled = amount.rayDiv(index);
+		uint256 amountScaled = amount.rayDivFloor(index); // round down: mint at most `amount` worth of shares
 		require(amountScaled != 0, Errors.CT_INVALID_MINT_AMOUNT);
 		_mint(user, amountScaled);
```

```diff
+	function rayDivFloor(uint256 a, uint256 b) internal pure returns (uint256) {
+		require(b != 0, Errors.MATH_DIVISION_BY_ZERO);
+		return (a * RAY) / b;
+	}
+
+	function rayDivCeil(uint256 a, uint256 b) internal pure returns (uint256) {
+		require(b != 0, Errors.MATH_DIVISION_BY_ZERO);
+		uint256 product = a * RAY;
+		return product / b + (product % b == 0 ? 0 : 1);
+	}
```

**Why it stops the exploit.** The share conversion that mattered is in `burn`: with the index at `271800000000999999999999998631966035920`, the helper's withdrawal of
`407,700,000,000` USDC is 1.49999… shares, which the original half-up `rayDiv` rounds to **1** share
burned. With `rayDivCeil` it burns **2**. In the replayed attack the helper deposits `543,600,000,002`
(2 shares), withdraws `407,700,000,000` (now burning both shares), deposits `271,800,000,001` (1 share)
and then asks for `407,700,000,000` again, more than its 1 share is worth: the pool's
`validateWithdraw` reverts with `"5"` (`VL_NOT_ENOUGH_AVAILABLE_USER_BALANCE`), the whole flash-loan
transaction reverts, and the attacker ends with 0 WETH while the rWETH reserve keeps its liquidity.
Rounding mint down closes the mirror trick (deposit just over half a share, get a whole share). The
index can still be pumped on an empty market, but with both conversions rounding against the user the
pumped index only reflects premiums the attacker paid in itself; seeding new markets remains a good operational
safeguard.

**Provenance.** Verichains
([analysis](https://blog.verichains.io/p/radiant-lending-pool-hack-analysis)) traces the drain to the
rounding of the scaled amount in `AToken.burn` on the freshly listed, empty USDC market. Radiant did not
ship a code fix for it: on 2024-01-19 it upgraded the pool to `LendingPoolUSDCnFix`
([`0xfe66094c…`](https://arbiscan.io/address/0xfe66094cd8d3e4e46dc7b39345fb7a252f71d51f#code)), whose
`resetOverrideUSDCnLiquidityIndex()` resets the USDCn index to `1e27`, and then to new LendingPool and
AToken implementations whose `mint`/`burn` still call `rayDiv`. The code change here is ours. It follows
the rounding rules Aave adopted in v3.5 (`TokenMath`: mint `rayDivFloor`, burn `rayDivCeil`,
[aave-v3-origin](https://github.com/aave-dao/aave-v3-origin/blob/main/src/contracts/protocol/libraries/helpers/TokenMath.sol)).
One deviation: Radiant's `balanceOf` still rounds half up, so a full withdrawal can ask for up to half a
wei more than the shares are worth, and the rounded-up burn could exceed the balance. `burn` therefore
caps the shares at the user's scaled balance (the pool already requires `amount <= balanceOf`, so the
cap is worth under 1 wei).

**Verified with Foundry.** The patched AToken is in
[patch/src/contracts/lending/tokenization/AToken.sol](patch/src/contracts/lending/tokenization/AToken.sol)
and [patch/src/contracts/lending/libraries/math/WadRayMath.sol](patch/src/contracts/lending/libraries/math/WadRayMath.sol);
its runtime ([patch/runtime/0xc0249d743a17ed44b4f9ee611b51d26ab2e26444.hex](patch/runtime/0xc0249d743a17ed44b4f9ee611b51d26ab2e26444.hex))
was compiled from the verified Arbiscan source with the settings that reproduce the deployed bytecode
exactly, and [test/RadiantCapital_patch.sol](test/RadiantCapital_patch.sol) etches it over the
implementation. The fork dump in this folder is sparse (the original `testExploit` reverts against it),
so the test first loads the EVM Playground's state fix-ups from
[patch/playground-state.json](patch/playground-state.json).

```bash
_shared/run_poc.sh 2024-01-RadiantCapital_exp --match-path test/RadiantCapital_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsReserveAndBorrowsWeth` (control, original code) | PASS: attacker ends with 90.055430124388189263 WETH, rUSDCn left with 0 USDC, 90.69 WETH lent out of rWETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `"5"`, attacker WETH 0, rWETH keeps its 5,000 WETH (replay liquidity), rUSDCn and Aave USDC balances unchanged |
| `test_patched_roundTripAtInflatedIndexIsNotProfitable` (functionality) | PASS: at the pumped index 2.718e38, 2 shares' worth mints 2 shares, a 1.5-share withdrawal burns both, and the next 1.5-share withdrawal reverts; the user paid in 815,400,000,003 and got back 407,700,000,000 (raw USDC units) |
| `test_patched_depositAndWithdrawStillWork` (functionality) | PASS: 1,000 USDC deposit mints 1,000 rUSDCn, partial and full (`type(uint256).max`) withdrawals return all 1,000 USDC; a 7.123456789012345678 WETH deposit at index ~1.011e27 is credited in full and withdrawn back to within 1 wei |

The EVM Playground above has no Patched mode for this page: the AToken implementation reaches the replay
only as a code override without a source view, so the patch is verified with Foundry only.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many PoCs
that do not compile together under one `forge build`):

```bash
_shared/run_poc.sh 2024-01-RadiantCapital_exp --mt testExploit -vvvvv
```

- RPC: an **Arbitrum archive** endpoint is required (the fork pins block 166,405,686 from 2024-01-02);
  pruned public RPCs will fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()`, with the logs:

```
[PASS] testExploit() (gas: 20846772)
Logs:
  Exploiter WETH balance before attack: 0.000000000000000000
  Exploiter WETH balance after attack: 90.055430124388189263

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: NeptuneMutual — https://neptunemutual.com/blog/how-was-radiant-capital-exploited/ ·
BeosinAlert — https://twitter.com/BeosinAlert/status/1742389285926678784 · attack tx
`0x1ce7e9a9e3b6dd3293c9067221ac3260858ce119ecb7ca860eac28b2474c7c9b`.*
