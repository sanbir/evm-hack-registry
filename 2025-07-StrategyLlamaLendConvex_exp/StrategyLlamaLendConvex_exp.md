# StrategyLlamaLendConvex share-accounting drain — a dust deposit minted strategy shares that redeemed for the strategy's entire Curve Lend position
> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/defi/slippage · vuln/logic/price-calculation · vuln/arithmetic/precision-loss
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Verified sources for the vulnerable strategy and its `TokenizedStrategy` implementation are vendored under [sources/](sources/).
---
## Key info
| | |
|---|---|
| **Loss** | 563.12 USDC (crvUSD-denominated drain of ~563 crvUSD from the strategy's Curve Lend / Convex position) [output.txt:1564-1565](output.txt) |
| **Vulnerable contract** | StrategyLlamaLendConvex — [`0x75b7DB3e11138134fe4744553b5e5e3D6546d289`](https://etherscan.io/address/0x75b7DB3e11138134fe4744553b5e5e3D6546d289) (impl [`0xD377919FA87120584B21279a491F82D5265A139c`](https://etherscan.io/address/0xD377919FA87120584B21279a491F82D5265A139c)) |
| **Attacker EOA** | [`0x29Bd2258485Da9f4224A99c512e14D4F64d81a50`](https://etherscan.io/address/0x29Bd2258485Da9f4224A99c512e14D4F64d81a50) |
| **Attack contract** | [`0x2114Ab8Bb9b69545A5C0923E63687Ee8CdAd269E`](https://etherscan.io/address/0x2114Ab8Bb9b69545A5C0923E63687Ee8CdAd269E) |
| **Attack tx** | [`0x2ff7c23dca7e9a86c70004696802cbd37d6a77fc4f3e02522b16617045b764f6`](https://etherscan.io/tx/0x2ff7c23dca7e9a86c70004696802cbd37d6a77fc4f3e02522b16617045b764f6) |
| **Chain / block / date** | Ethereum mainnet / fork block 22,929,492 / 2025-07 |
| **Compiler** | Solidity `^0.8.18` (strategy) over Yearn `tokenized-strategy` / `tokenized-strategy-periphery` (`>=0.8.18`), `^0.8.10` test |
| **Bug class** | A permissionless `deposit`/`redeem` path trusted the strategy's own share accounting and the underlying Curve Lend vault's realized redemption, while the default 3-arg `redeem` accepts a 100% loss — letting a dust redeemer claim far more crvUSD than it ever put in |

## TL;DR

StrategyLlamaLendConvex is a Yearn V3 "tokenized strategy" that takes `crvUSD` as its asset and routes it into a Curve Lend vault (an ERC-4626), then stakes the resulting Curve Lend LP tokens into Convex. The strategy's outstanding shares (~2,106) are backed by a stored `totalAssets` of only ~563 crvUSD, the bulk of the strategy's TVL being its staked Curve Lend position. Because of the way the Yearn base layer converts between shares and assets — and because the public 3-argument `redeem()` defaults `maxLoss` to `MAX_BPS` (100%) — a redeemer's share-to-asset conversion is allowed to pull a wildly larger crvUSD amount out of the underlying Curve Lend vault than the redeemer deposited.

In the reproduced attack, the contract swaps **124 USDC** (6 decimals) into **~0.000123 crvUSD** (123,411,030,236,456 wei) via Uniswap V3 [output.txt:1685](output.txt), deposits that dust into the strategy and receives **123,411,030,236,456 strategy shares** [output.txt:1896](output.txt), then immediately redeems those same shares. The redeem path calls `freeFunds(563,221,965,140,998,507,311)` — i.e. the strategy frees **~563 crvUSD** from its Curve Lend position [output.txt:1945](output.txt) — and transfers all **563.22 crvUSD** back to the attacker [output.txt:2110](output.txt). Swapping that back through the crvUSD/USDC Curve pool yields **563.124207 USDC** [output.txt:2174](output.txt), for a net profit of **+563 USDC** from a **0.00012 crvUSD** seed.

The flaw is not in Curve Lend or Convex. It is in the strategy/base-layer combination: (1) the strategy's `_freeFunds` uses `vault.previewWithdraw(assets)` to decide how many Curve Lend shares to unstake, where `assets` is whatever the Yearn share conversion hands it; (2) the Yearn 3-arg `redeem` defaults to `maxLoss = MAX_BPS`, so any discrepancy between the converted `assets` figure and the actually-freed crvUSD is silently booked as an accepted "loss" rather than reverting; and (3) the underlying Curve Lend vault's `redeem` realizes the full value of the unstaked LP shares for the redeemer. Together these let a redeemer extract the strategy's own position value against dust shares.

## Background — what StrategyLlamaLendConvex does

StrategyLlamaLendConvex is a yield-strategy wrapper built on Yearn's `tokenized-strategy` framework ([sources/StrategyLlamaLendConvex_75b7DB/src_StrategyLlamaLendConvex.sol](sources/StrategyLlamaLendConvex_75b7DB/src_StrategyLlamaLendConvex.sol)). Its single `asset` is **crvUSD**. Funds flow through three layers:

1. **Curve Lend vault** — an ERC-4626 (address from the trace, `Vault`) that accepts crvUSD deposits, lends them out through the crvUSD controller/LLAMMA, and issues LP ("vault") shares. Curve Lend vaults mint shares at a heavy 1000:1 dilution on deposit (the strategy's own comment: *"Curve Lend vaults are diluted 1000:1 on deposit"*).
2. **Convex staking** — the strategy deposits its Curve Lend LP tokens into a Convex pool (`booster.deposit(pid, ..., true)`) and accrues CRV/CVX rewards through a `BaseRewardPool`. The strategy's "staked balance" is `rewardsContract.balanceOf(address(this))` in LP-share units.
3. **Yearn tokenized-strategy base layer** — `Base4626Compounder` + `TokenizedStrategy` ([sources/TokenizedStrategy_D37791/TokenizedStrategy.sol](sources/TokenizedStrategy_D37791/TokenizedStrategy.sol)) provide the ERC-4626-like interface to end users (strategy shares minted against crvUSD), profit-locking, fee logic, and the `_deployFunds` / `_freeFunds` hooks the strategy overrides.

The strategy reports its total assets as `balanceOfAsset() + valueOfVault()`, where `valueOfVault() = vault.convertToAssets(balanceOfVault() + balanceOfStake())`. At the fork block the stored `totalAssets` is **~563 crvUSD** while `totalSupply` of strategy shares is **~2,106** — i.e. the strategy's accounting is heavily share-diluted relative to its crvUSD book value. That mismatch is the load-bearing precondition for the exploit.

## The vulnerable code

### 1. `_deployFunds` / `_freeFunds` — the permissionless deposit/redeem hooks
From [Base4626Compounder.sol](sources/StrategyLlamaLendConvex_75b7DB/lib_tokenized-strategy-periphery_src_Bases_4626Compounder_Base4626Compounder.sol):

```solidity
function _deployFunds(uint256 _amount) internal virtual override {
    vault.deposit(_amount, address(this));
    _stake();
}

function _freeFunds(uint256 _amount) internal virtual override {
    // Use previewWithdraw to round up.
    uint256 shares = vault.previewWithdraw(_amount);

    uint256 vaultBalance = balanceOfVault();
    if (shares > vaultBalance) {
        unchecked { _unStake(shares - vaultBalance); }
        shares = Math.min(shares, balanceOfVault());
    }
    vault.redeem(shares, address(this), address(this));
}
```

`_amount` here is whatever the Yearn base layer's share conversion computed as the crvUSD to free (see §2). `_freeFunds` converts that crvUSD figure into Curve Lend **vault shares** via `vault.previewWithdraw`, unstakes exactly that many LP shares from Convex, and redeems them. There is **no slippage check** on the final `vault.redeem` and **no cap** tying the unstaked amount to the redeemer's actual pro-rata share of the strategy.

### 2. The 3-arg `redeem` defaults `maxLoss = MAX_BPS`
From [TokenizedStrategy.sol](sources/TokenizedStrategy_D37791/TokenizedStrategy.sol):

```solidity
function redeem(uint256 shares, address receiver, address owner)
    external returns (uint256)
{
    // We default to not limiting a potential loss.
    return redeem(shares, receiver, owner, MAX_BPS);   // MAX_BPS = 100% loss accepted
}
```

Inside `_withdraw`, if the freed crvUSD is less than the computed `assets`, the gap is recorded as `loss`, the requirement `loss <= (assets * maxLoss) / MAX_BPS` is checked, and — when `maxLoss == MAX_BPS` — **any loss is accepted**:

```solidity
if (idle < assets) {
    unchecked { IBaseStrategy(address(this)).freeFunds(assets - idle); }
    idle = _asset.balanceOf(address(this));
    if (idle < assets) {
        unchecked { loss = assets - idle; }
        if (maxLoss < MAX_BPS) {
            require(loss <= (assets * maxLoss) / MAX_BPS, "too much loss");
        }
        assets = idle;   // withdrawer simply receives whatever was freed
    }
}
S.totalAssets -= (assets + loss);
```

The comment on the 3-arg overload is explicit: *"We default to not limiting a potential loss."* A loss check that fires at 100% never fires at all.

### 3. Share/asset conversion uses effective (unlocked) supply
```solidity
function _totalSupply(StrategyData storage S) internal view returns (uint256) {
    return S.totalSupply - _unlockedShares(S);
}
function _convertToAssets(StrategyData storage S, uint256 shares, Math.Rounding _rounding)
    internal view returns (uint256)
{
    uint256 supply = _totalSupply(S);
    return supply == 0 ? shares : shares.mulDiv(_totalAssets(S), supply, _rounding);
}
```

Because `_totalSupply` subtracts the strategy's own unlocked profit shares, the effective PPS a redeemer is quoted can diverge sharply from `totalAssets / totalSupply`. In this run the redeemer's dust shares were converted to an `assets` figure that, after `vault.previewWithdraw`, mapped onto the strategy's **entire** staked Curve Lend position — `freeFunds` was asked to free **563.22 crvUSD** [output.txt:1945](output.txt) — and the 100%-loss default let that through unchecked.

### 4. `vaultsMaxWithdraw` cap is also vault-side, not redeemer-side
```solidity
function vaultsMaxWithdraw() public view override returns (uint256) {
    return vault.convertToAssets(
        Math.min(vault.maxRedeem(gauge), balanceOfStake() + balanceOfVault())
    );
}
```
The withdraw limit reflects how much the **strategy as a whole** can pull from Curve Lend (bounded by gauge redeemability), not what an individual redeemer is owed. Once the redeemer's shares clear `_maxRedeem`, the full vault-side capacity is reachable.

## Root cause — why it was possible

1. **100% default loss acceptance on `redeem`.** The public 3-arg `redeem(shares, receiver, owner)` passes `maxLoss = MAX_BPS`, so the `_withdraw` invariant that would otherwise revert on "freed < expected" never engages. Any divergence between the strategy's share-to-asset conversion and the underlying Curve Lend vault's realized payout is silently booked as an accepted loss.
2. **Share/asset conversion drift between deposit and redeem.** The strategy's effective `_totalSupply` (after subtracting unlocked profit shares) and its stored `totalAssets` (~563 crvUSD against ~2,106 raw shares) mean the crvUSD value the Yearn layer hands to `_freeFunds` for a given share amount is not tied 1:1 to what that share "paid in." In this fork state the redeemer's dust shares were converted to an `assets` figure that mapped, via `vault.previewWithdraw`, to the strategy's whole Curve Lend stake.
3. **`_freeFunds` unstakes LP shares based on the converted crvUSD figure with no pro-rata bound.** `_freeFunds` computes `shares = vault.previewWithdraw(assets)`, unstakes that many LP shares from Convex, and redeems them — there is no check that the amount being unstaked is bounded by the redeemer's actual contribution to the strategy.
4. **No slippage / min-out on the underlying `vault.redeem`.** The final `vault.redeem(shares, address(this), address(this))` passes no minimum, so whatever crvUSD Curve Lend returns is what the redeemer receives.
5. **Fully permissionless entry and exit.** `deposit` and `redeem` have no whitelist; `_deployFunds`/`_freeFunds` are called from these public paths (the base layer's own comments warn they *"can be sandwiched or otherwise manipulated"*). The strategy stored ~563 crvUSD of strategy-side TVL inside a permissionless wrapper, so the position was reachable by any caller with dust capital.

## Preconditions

- **Permissionless** — no privileged role, no flash loan required (the attack self-funds with only 124 USDC, ~$124).
- The strategy must hold a Curve Lend / Convex position whose strategy-side `totalAssets` is small relative to its raw share supply (the share-accounting drift precondition). At the fork block `totalAssets ≈ 563 crvUSD`, `totalSupply ≈ 2,106` shares.
- Sufficient redeemable liquidity in the underlying crvUSD controller so that `vault.maxRedeem(gauge)` ≥ the amount the attack asks for. At the fork block the controller held ~3.96e24 crvUSD [output.txt:1917](output.txt), far above the ~563 crvUSD drained.

## Attack walkthrough (with on-chain numbers from the trace)

Seed: `deal(USDC, address(this), 124)` — **124 USDC** (6 decimals) [test/StrategyLlamaLendConvex_exp.sol](test/StrategyLlamaLendConvex_exp.sol).

| Step | Action | Amount (trace) | Source |
|------|--------|----------------|--------|
| 1 | Swap 124 USDC → crvUSD via Uniswap V3 (0.3% pool) | in: 124 USDC; out: **123,411,030,236,456 crvUSD-wei** (~0.000123 crvUSD) | [output.txt:1685](output.txt) |
| 2 | `Strategy.deposit(123,411,030,236,456, this)` | crvUSD in: 123,411,030,236,456; strategy shares minted: **123,411,030,236,456** (1:1) | [output.txt:1896](output.txt) |
| 2a | (inside deposit) `_deployFunds` → `vault.deposit` → crvUSD sent to crvUSD controller; Curve Lend LP minted **122,496,674,660,690,296**; LP staked to Convex `CurveVoterProxy` / `LiquidityGaugeV6` / `BaseRewardPool` | | [output.txt:1724,1820,1877](output.txt) |
| 3 | `Strategy.redeem(123,411,030,236,456, this, this)` (3-arg → `maxLoss=MAX_BPS`) | strategy shares burnt: 123,411,030,236,456 | [output.txt:1905,2110](output.txt) |
| 3a | (inside redeem) `_convertToAssets` → `assets`; `freeFunds(563,221,965,140,998,507,311)` called — strategy asked to free **~563.22 crvUSD** | freed target: 563,221,965,140,998,507,311 | [output.txt:1945](output.txt) |
| 3b | `_freeFunds`: `vault.previewWithdraw(563.22 crvUSD)` = **559,049,038,756,430,813,791,588** LP shares; unstake that many LP via `rewardsContract.withdrawAndUnwrap`; `vault.redeem(559,049,038,756,430,813,791,588)` returns **563,221,965,140,998,507,311 crvUSD** from the controller | | [output.txt:1959,2058,2069](output.txt) |
| 3c | Strategy transfers **563,221,965,140,998,507,311 crvUSD** to attacker | received: 563,221,965,140,998,507,311 (~563.22 crvUSD) | [output.txt:2110](output.txt) |
| 4 | Swap proceeds crvUSD → USDC via crvUSD/USDC Curve pool (`exchange(1,0,…)`) | in: 563,221,965,140,998,507,311 crvUSD; out: **563,124,207 USDC** (6 decimals) | [output.txt:2069,2174](output.txt) |

**Profit/loss accounting:**
- USDC in (seed): 124
- USDC out (final balance): 563.124207
- **Net profit: +563.124207 USDC** (asserted `usdcAfter - usdcBefore > 500e6` and `crvUsdRedeemed > seed * 1e6`, both pass) [test/StrategyLlamaLendConvex_exp.sol](test/StrategyLlamaLendConvex_exp.sol)
- Drain on the strategy: the strategy's Curve Lend position shrank by ~563 crvUSD (559,049,038,756,430,813,791,588 LP shares burnt) — the redeemer put in 0.00012 crvUSD and pulled out 563 crvUSD.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker contract
    participant S as StrategyLlamaLendConvex
    participant TS as TokenizedStrategy base
    participant CL as Curve Lend Vault
    participant CVX as Convex Booster/Rewards
    participant C as crvUSD Controller

    A->>A: swap 124 USDC to ~0.000123 crvUSD via Uniswap V3
    A->>S: deposit(0.000123 crvUSD)
    S->>TS: _convertToShares -> mint 0.000123 shares (PPS~1)
    S->>CL: vault.deposit(0.000123 crvUSD) -> LP shares
    S->>CVX: booster.deposit(LP) -> stake
    S-->>A: 0.000123 strategy shares

    A->>S: redeem(0.000123 shares)  maxLoss = MAX_BPS
    S->>TS: _convertToAssets(shares) -> assets
    TS->>S: freeFunds(563.22 crvUSD)
    S->>CL: vault.previewWithdraw(563.22) = 559.05e21 LP
    S->>CVX: withdrawAndUnwrap(559.05e21 LP)
    S->>CL: vault.redeem(559.05e21 LP, no min)
    CL->>C: pull 563.22 crvUSD
    CL-->>S: 563.22 crvUSD
    S-->>A: 563.22 crvUSD  (loss accepted, no revert)

    A->>CL: exchange crvUSD -> USDC
    CL-->>A: 563.124207 USDC
```

```mermaid
flowchart TD
    D[Dust crvUSD deposit] --> SH[mint strategy shares at drifted PPS]
    SH --> R[redeem shares]
    R --> CV[_convertToAssets -> assets figure]
    CV --> FF[_freeFunds assets]
    FF --> PW[vault.previewWithdraw assets -> LP shares]
    PW --> UN[unstake + redeem LP from Curve Lend]
    UN --> OUT[crvUSD out >> crvUSD in]
    OUT --> ML{3-arg redeem maxLoss=MAX_BPS}
    ML -->|accepts any loss, no revert| PROFIT[attacker keeps full crvUSD]
    style ML fill:#fdd
    style OUT fill:#fed
```

## Remediation

1. **Do not accept unbounded loss on permissionless redemptions.** Change the strategy's redeem entrypoint (or the base-layer default for this strategy) so the public path uses a sane `maxLoss` (e.g. 0 or a small BPS), reverting whenever `freed < expected` instead of `MAX_BPS`. The `redeem(..., maxLoss)` overload already exists — the strategy should enforce a tight cap rather than inherit the 100% default.
2. **Bound `_freeFunds` to the redeemer's pro-rata contribution.** Before unstaking, verify the LP-share amount being freed corresponds to the redeemer's actual share of `totalAssets`, not to a conversion that can drift with the strategy's profit-unlock accounting.
3. **Add slippage protection on the underlying `vault.redeem`.** Pass a `minOut` (or post-check the realized crvUSD) in `_freeFunds` so a redemption that returns materially less than `vault.previewRedeem` quoted is rejected.
4. **Reconcile the strategy's share accounting with Curve Lend's realized redemptions.** Either report `totalAssets` from the realized Curve Lend value consistently, or gate redemptions on `vaultsMaxWithdraw` per-redeemer rather than per-strategy.
5. **Whitelist / rate-limit deposits and redeems** (or use a keeper-gated withdraw) so the position cannot be reached by an arbitrary caller with dust capital, matching the base layer's own warning that these hooks are sandwichable.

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
keep working, and new depositors get exactly what they pay for. The Remediation items above (a
`maxLoss` cap, slippage bounds on the Curve Lend redeem, bounding `_freeFunds`, whitelisting) do not
address this cause: the trace shows `freeFunds()` returning the full amount it was asked for. The
write-up's "124 USDC" seed is 124 wei, 0.000124 USDC.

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
