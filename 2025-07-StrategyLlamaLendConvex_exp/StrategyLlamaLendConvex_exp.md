# StrategyLlamaLendConvex Exploit — An Empty Vault Still Held 563 crvUSD, So a Dust Deposit Owned All of It
> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/incorrect-accounting · vuln/logic/missing-check
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Verified sources for the vulnerable strategy and its `TokenizedStrategy` implementation are vendored under [sources/](sources/).
---
## Key info
| | |
|---|---|
| **Loss** | **563.22 crvUSD**, sold for 563.12 USDC ([output.txt:2110](output.txt), [output.txt:2174](output.txt)). It was all that the strategy still held |
| **Vulnerable contract** | StrategyLlamaLendConvex — [`0x75b7DB3e11138134fe4744553b5e5e3D6546d289`](https://etherscan.io/address/0x75b7DB3e11138134fe4744553b5e5e3D6546d289) (impl [`0xD377919FA87120584B21279a491F82D5265A139c`](https://etherscan.io/address/0xD377919FA87120584B21279a491F82D5265A139c)) |
| **Attacker EOA** | [`0x29Bd2258485Da9f4224A99c512e14D4F64d81a50`](https://etherscan.io/address/0x29Bd2258485Da9f4224A99c512e14D4F64d81a50) |
| **Attack contract** | [`0x2114Ab8Bb9b69545A5C0923E63687Ee8CdAd269E`](https://etherscan.io/address/0x2114Ab8Bb9b69545A5C0923E63687Ee8CdAd269E) |
| **Attack tx** | [`0x2ff7c23dca7e9a86c70004696802cbd37d6a77fc4f3e02522b16617045b764f6`](https://etherscan.io/tx/0x2ff7c23dca7e9a86c70004696802cbd37d6a77fc4f3e02522b16617045b764f6) |
| **Chain / block / date** | Ethereum mainnet / fork block 22,929,492 / 2025-07 |
| **Compiler** | Solidity `^0.8.18` (strategy) over Yearn `tokenized-strategy` / `tokenized-strategy-periphery` (`>=0.8.18`), `^0.8.10` test |
| **Bug class** | Wrong price for an empty vault: assets without owners go to the next depositor |

## TL;DR

A Yearn strategy had no users left, but it still held 563 crvUSD of profit. The code treats a vault without shares as a new, empty vault and sells the first shares for 1 crvUSD each. It didn't check that there was already money inside. The attacker deposited 0.0001 crvUSD, became the only owner, and withdrew everything.

1. The attacker swaps 124 wei of USDC (0.000124 USDC) and gets **0.000123 crvUSD** ([output.txt:1685](output.txt)).
2. They deposit it. The strategy sees no active shares and gives one share for each crvUSD
   ([output.txt:1896](output.txt)).
3. These are now the only shares, so they own 100% of the strategy.
4. They redeem them. The strategy takes **563.22 crvUSD** out of Curve Lend and pays it
   ([output.txt:1945](output.txt), [output.txt:2110](output.txt)).
5. They sell the crvUSD for **563.12 USDC** ([output.txt:2174](output.txt)).

---

## Background — what StrategyLlamaLendConvex does

It is a Yearn V3 strategy. Users deposit crvUSD, the strategy lends it on Curve Lend, and puts the lending shares into Convex
for extra rewards. Most of the logic is in a shared contract, `TokenizedStrategy`.

**How profit is paid.** A strategy doesn't give new profit to users at once. It creates extra shares for the profit and keeps
them itself. They "unlock" slowly over some days: they count less and less, so every other share becomes worth more. This
prevents people from entering one minute before a profit.

So there are two numbers:

| | |
|---|---|
| Raw supply | all shares, including those of the strategy itself |
| **Active supply** | raw supply minus unlocked profit shares |

The price uses the active supply.

**The state before the attack** (read at the fork block in the patch test):

| | |
|---|---:|
| Raw supply | about 2,106 shares, all of them unlocked profit shares |
| Active supply | **0** |
| Assets | **563.22 crvUSD** |

All users had left. The profit that unlocked after that had no owner.

---

## The vulnerable code

### 1. No shares means "one share costs one crvUSD"

```solidity
function _convertToShares(StrategyData storage S, uint256 assets, Math.Rounding _rounding)
    internal view returns (uint256)
{
    // Saves an extra SLOAD if values are non-zero.
    uint256 totalSupply_ = _totalSupply(S);
    // If supply is 0, PPS = 1.
    if (totalSupply_ == 0) return assets;          // ⚠️ even if the vault holds money

    uint256 totalAssets_ = _totalAssets(S);
    ...
}
```
([TokenizedStrategy.sol:2169-2187](sources/TokenizedStrategy_D37791/TokenizedStrategy.sol#L2169-L2187))

### 2. The active supply can be 0 while there are assets

```solidity
function _totalSupply(StrategyData storage S) internal view returns (uint256) {
    return S.totalSupply - _unlockedShares(S);
}
```
([TokenizedStrategy.sol:2162-2166](sources/TokenizedStrategy_D37791/TokenizedStrategy.sol#L2162-L2166))

---

## Root cause — why it was possible

**The code assumes that a vault without shares has no money.** This is true on the first day. It isn't true after all users
have left and more profit has unlocked.

The price of a share jumped inside one transaction:

| | Active supply | Assets | One share is worth |
|---|---:|---:|---:|
| Before the deposit | 0 | 563.22 | 1 crvUSD (by definition) |
| After the deposit | 0.000123 | 563.22 | **about 4.6 million crvUSD** |

The deposit used the first price and the withdrawal used the second one.

### What is not the cause

- **`redeem()` accepts any loss by default.** This setting is only used when the strategy can't pay the full amount. Here it
  paid the full 563.22 crvUSD, so no loss was accepted.
- **Curve Lend and Convex.** They returned what the strategy asked for. The strategy asked for everything, because the
  attacker's shares really were 100% of the supply.
- **Anyone can deposit and withdraw.** This is normal for a vault.

---

## Preconditions

- The active supply is 0.
- The strategy still has assets.
- A tiny amount of crvUSD. The attack needs no flash loan.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Swap 124 wei of USDC for crvUSD on Uniswap V3 | 0.000123411030236456 crvUSD | [output.txt:1685](output.txt) |
| 2 | `deposit()` | 0.000123411030236456 shares | [output.txt:1896](output.txt) |
| 3 | `redeem()` with all shares | | [output.txt:1905](output.txt) |
| 4 | The strategy asks Curve Lend for all assets | 563.221965140998507311 crvUSD | [output.txt:1945](output.txt) |
| 5 | The attacker receives it | 563.221965140998507311 crvUSD | [output.txt:2110](output.txt) |
| 6 | Sell it on Curve | 563.124207 USDC | [output.txt:2174](output.txt) |

The number in step 4 shows the cause. It is exactly the old assets plus the attacker's own deposit:

```
563.221841729968270855 + 0.000123411030236456 = 563.221965140998507311
```

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant S as Strategy
    participant C as Curve Lend and Convex

    Note over S: 0 active shares, 563.22 crvUSD
    A->>S: deposit 0.000123 crvUSD
    rect rgb(255,235,238)
    S->>S: no shares, so 1 share = 1 crvUSD
    S-->>A: 0.000123 shares (100% of the supply)
    end
    A->>S: redeem all shares
    S->>C: withdraw 563.22 crvUSD
    C-->>S: 563.22 crvUSD
    S-->>A: 563.22 crvUSD
```

### Who owns the 563 crvUSD?

```mermaid
flowchart LR
    U["All users leave"] --> P["Late profit unlocks<br/>563 crvUSD, 0 active shares"]
    P --> D["Next deposit<br/>any size"]
    D -->|"original code"| X["owns 100%"]
    D -->|"fixed code"| Y["dead shares own the 563 crvUSD<br/>depositor owns the deposit"]

    style X fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Y fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Handle "no shares, but assets" as a special case.** Create shares for the existing assets first and give them to an
   address that nobody controls. Yearn does this since version 3.1.0.
2. **Or never let the supply reach 0.** Lock a small number of shares forever when the vault is created.
3. **Clean up empty strategies.** After the last user leaves, move the remaining money to the treasury.
4. **Test the end of a vault's life.** Many tests check the first deposit. Few check a deposit after everyone has left and more
   profit has arrived.

---

## Fix

**Mint dead shares for booked assets that no shares claim.** In the shared Yearn
`TokenizedStrategy` implementation that the strategy delegatecalls into, `deposit()`, `mint()` and
`report()` now start with `_mintDeadShares()`. When the effective share supply is 0 but
`totalAssets` is not, the helper mints shares 1:1 against those assets to `0x…dEaD`, an address
that can never redeem them. Only a constant, the helper and its three call sites are added. The
storage layout, the interface, the immutables and the conversion functions are unchanged. This
adapts the fix Yearn later shipped in `TokenizedStrategy` v3.1.0
([PR #112](https://github.com/yearn/tokenized-strategy/pull/112)).

```diff
     /// @notice Seconds per year for max profit unlocking time.
     uint256 internal constant SECONDS_PER_YEAR = 31_556_952; // 365.2425 days
 
+    /// @notice Holder of dead shares minted against assets no shares claim.
+    address internal constant DEAD_ADDRESS =
+        0x000000000000000000000000000000000000dEaD;
+
 ...
     ) external nonReentrant returns (uint256 shares) {
         // Get the storage slot for all following calls.
         StrategyData storage S = _strategyStorage();
+        // Assets with no shares against them go to dead shares first.
+        _mintDeadShares(S);
 
         // Deposit full balance if using max uint.
 ...
     ) external nonReentrant returns (uint256 assets) {
         // Get the storage slot for all following calls.
         StrategyData storage S = _strategyStorage();
+        // Assets with no shares against them go to dead shares first.
+        _mintDeadShares(S);
 
         // Checking max mint will also check if shutdown.
 ...
+    /**
+     * @dev If no shares are outstanding but assets are still booked,
+     * mint shares for them to {DEAD_ADDRESS} at PPS = 1. Otherwise the
+     * next shares issued at PPS = 1 would be the only claim on them.
+     */
+    function _mintDeadShares(StrategyData storage S) internal {
+        if (_totalSupply(S) == 0 && _totalAssets(S) != 0) {
+            _mint(S, DEAD_ADDRESS, _totalAssets(S));
+        }
+    }
+
 ...
         // Cache storage pointer since its used repeatedly.
         StrategyData storage S = _strategyStorage();
+        // Assets with no shares against them go to dead shares first.
+        _mintDeadShares(S);
 
         // Tell the strategy to report the real total assets it has.
```

**Why it stops the exploit.** At the fork block the strategy holds about 2,106 raw shares, but all
of them are its own profit-lock shares and have fully unlocked. `_totalSupply()` subtracts unlocked
shares, so the effective supply `totalSupply()` is 0. Meanwhile the strategy still books
`totalAssets = 563.221841729968270855` crvUSD (both values are read from the fork in the patch
test). The original code priced a deposit into that state at 1 share per crvUSD. The attacker's
0.000123 crvUSD minted 123,411,030,236,456 shares that were the only claim on the whole book, and
`redeem()` then asked `freeFunds()` for 563.22 crvUSD and paid it all out. That redeem lost nothing,
so the 100% `maxLoss` default of the 3-argument `redeem()` played no part.

With the fix, `deposit()` first mints 563.221841729968270855 dead shares. The dust deposit is then
priced against them at PPS = 1 and buys 123,411,030,236,456 shares out of about 563.22e18, a claim
on 0.000123 crvUSD only. The attack runs to the end and gains nothing: the attacker ends with 123
wei of USDC from its 124-wei seed. The strategy still books 563.221841729968270855 crvUSD, now held
by the dead shares, and its Convex stake changes by 1 wei.

`report()` gets the same call because a report at zero supply recreates the state. It locks the new
profit as shares priced 1:1, and once those shares unlock, the effective supply is again only what
later depositors hold. In the patch test, management turns profit locking back on, a keeper reports
245.86 crvUSD of profit, and someone deposits 0.0001 crvUSD and waits out the unlock. On the
original code that deposit redeems 809.08 crvUSD. On the patched code it redeems 0.000144 crvUSD:
the deposit plus its pro-rata share of the unlocked profit, the same rate the dead shares earn.

**Provenance.** No post-mortem, fix commit or patched redeploy of this strategy was found. The only
record of the incident is the [defimon alert](https://t.me/defimon_alerts/1495), which gives
addresses and the transaction but no root cause. Yearn later fixed this class of bug in
`TokenizedStrategy` v3.1.0 ([PR #112](https://github.com/yearn/tokenized-strategy/pull/112), merged
2026-06-19). The PR "mints dead shares for unsolicited assets before first deposit to avoid first
depositor capture". Its `_accrue()` mints shares to `DEAD_ADDRESS` for assets accrued while the
supply is below a `MINIMUM_SUPPLY` floor of 1e3, at PPS = 1 when there is no earlier PPS. The PR
does not say it was a response to this incident. The deployed v3.0.4 code has no `_accrue()`, so we
adopt only the intent:

- A helper called from the three entry points that issue shares at the current price mints the dead
  shares.
- The trigger is `supply == 0`, the state in this incident, not v3.1.0's floor and its
  constant-accrual machinery, which need new storage.
- Minting at PPS = 1 keeps the existing zero-supply branch of the views (PPS = 1) consistent with
  what `deposit()` and `mint()` then charge, so the conversion functions stay unchanged.

The orphaned assets are not recovered: they stay with the dead shares. Deposits, mints and reports
keep working, and new depositors get exactly what they pay for. Other hardening (a
`maxLoss` cap, slippage bounds on the Curve Lend redeem, bounding `_freeFunds`, whitelisting) does not
address this cause: the trace shows `freeFunds()` returning the full amount it was asked for.

**Verified with Foundry.** The patched source
([patch/src/TokenizedStrategy.sol](patch/src/TokenizedStrategy.sol)) is compiled with the
on-chain implementation's exact compiler settings, with the `FACTORY` immutable carried over, and
etched over the implementation at the fork block
([patch/runtime/](patch/runtime/0xd377919fa87120584b21279a491f82d5265a139c.hex)).
[test/StrategyLlamaLendConvex_patch.sol](test/StrategyLlamaLendConvex_patch.sol) runs the same
attack against both versions:

```bash
_shared/run_poc.sh 2025-07-StrategyLlamaLendConvex_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_dustDepositDrainsStrategy` (control, original code) | PASS: attacker 0.000124 → 563.124207 USDC; strategy `totalAssets` 563.22 → 0 crvUSD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: attacker ends with 0.000123 USDC; 563.221841729968270855 dead shares; `totalAssets` unchanged at 563.22 crvUSD; Convex stake down 1 wei |
| `test_patched_mintPricedAgainstDeadShares` (the `mint()` path) | PASS: 123,411,030,236,456 shares cost 0.000123411030236456 crvUSD, 1 wei of crvUSD per share, and are worth exactly that |
| `test_patched_depositsAndRedeemsWork` (functionality, real fork state) | PASS: deposits of 1,000 and 500 crvUSD mint 1:1, and redeeming the 1,000 shares returns 1,000.000000000000000000 crvUSD |
| `test_vulnerable_reportAtZeroSupplyStillDrainable` (control, `report()` path) | PASS: after a 245.86 crvUSD profit report and the unlock, a 0.0001 crvUSD deposit redeems 809.08 crvUSD |
| `test_patched_reportKeepsOrphanedAssetsDead` (`report()` path, patched) | PASS: the same deposit redeems 0.000144 crvUSD; `report()` minted the 563.22 dead shares |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed implementation. "Go to the fix" stops in `_mintDeadShares()`, where
`deposit()` mints the 563.22 dead shares before pricing the dust deposit.

## How to reproduce

The PoC runs fully **OFFLINE** via the shared anvil harness from the committed `anvil_state.json` — no RPC needed. From the registry root:

```bash
_shared/run_poc.sh 2025-07-StrategyLlamaLendConvex_exp -vvvvv
```

- Chain / fork: Ethereum mainnet, fork block **22,929,492**.
- Expected `[PASS]` tail with the attacker balance lines:
  ```
  [PASS] testExploit() (gas: 1400507)
  Attacker Before exploit USDC Balance: 0.000000
  Attacker After exploit USDC Balance: 563.124207
  ```
  ([output.txt:1562-1565](output.txt)). The two `assertGt` guards (`crvUsdRedeemed > seed * 1e6` and `usdcAfter - usdcBefore > 500e6`) both pass ([output.txt:2128-2132](output.txt)).

*Reference: https://t.me/defimon_alerts/1495*
