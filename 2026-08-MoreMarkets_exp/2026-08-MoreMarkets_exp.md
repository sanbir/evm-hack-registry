# More Markets Exploit — A Paused Ankr Function Had a Second Door, and 1 FLOW Bought Tokens Worth 1.2

<!-- non-defihacklabs: Crypto Training original detection & analysis (Twitter hack alerting) -->

> **Vulnerability classes:** vuln/logic/missing-check · vuln/access-control/missing-validation · vuln/logic/price-calculation

> **Reproduction:** isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt).
> The PoC replays the live helper calldata from attack tx [`0x2b2e6ea6…`](https://evm.flowscan.io/tx/0x2b2e6ea6cc7dabeec83941abfdc22dd7fa53a58f327af0fccb73a0ed8a3f66c9) against fork block **76,986,327**.

---

## Key info

| | |
|---|---|
| **Loss** | **15,488,124.145 WFLOW** emptied from `mFlowWFLOW` (~**$9.3M** detector impact at Blockaid's print). Helper keeps **9,819,641.048 native FLOW** after unwrapping the last borrow plus **13,307,608.86 aANKRFLOW** collateral left in the pool. |
| **Vulnerable contract** | Ankr's `FlowStakingPool` [`0xFE8189A3016cb6A3668b8ccdAC520CE572D4287a`](https://evm.flowscan.io/address/0xFE8189A3016cb6A3668b8ccdAC520CE572D4287a), implementation `0x213A1525C30b86B9668a0c98fD177b3d3aF1f5A6`, function `stakeBondsWithCode()`. **Victim:** the More Markets pool [`0xbC92aaC2…2c8d`](https://evm.flowscan.io/address/0xbC92aaC2DBBF42215248B5688eB3D3d2b32F2c8d), which accepted the tokens as collateral |
| **Drained aToken** | `mFlowWFLOW` [`0x02BF4bd0…c059`](https://evm.flowscan.io/address/0x02BF4bd075c1b7C8D85F54777eaAA3638135c059) |
| **Collateral** | Ankr Staked FLOW (`ANKRFLOW` / `ankrFLOWEVM`) [`0x1b97100e…4bdb`](https://evm.flowscan.io/address/0x1b97100eA1D7126C4d60027e231EA4CB25314bdb); bonded LST `aFLOWEVMb` [`0xd6Fd0216…8d4A`](https://evm.flowscan.io/address/0xd6Fd021662B83bb1aAbC2006583A62Ad2Efb8d4A) |
| **Attacker EOA** | [`0xa1E4B05F…A7Cc`](https://evm.flowscan.io/address/0xa1E4B05F9A0425136045D8fC8A4978B25bB6A7Cc) |
| **Attack helper** | [`0xA0C2fe72…3702`](https://evm.flowscan.io/address/0xA0C2fe72aD9b640994A9c4252F25Fb058DDb3702) (unverified; deploy [`0xca9cf3f4…`](https://evm.flowscan.io/tx/0xca9cf3f4600f337027611d69fad7392093afc21e2f195364269a6d3ddbfc971c) @ 76,984,490) |
| **Attack tx** | [`0x2b2e6ea6cc7dabeec83941abfdc22dd7fa53a58f327af0fccb73a0ed8a3f66c9`](https://evm.flowscan.io/tx/0x2b2e6ea6cc7dabeec83941abfdc22dd7fa53a58f327af0fccb73a0ed8a3f66c9) @ block **76,986,328** |
| **Chain / block / date** | Flow EVM (chainId **747**) / fork **76,986,327** / 2026-08-31 |
| **Compiler** | `FlowStakingPool`: Solidity **v0.8.16**, optimizer 200 runs. More Markets Pool: Solidity **v0.8.10**, optimizer 100000 runs |
| **Bug class** | Missing pause check on a second entry point, which mints tokens at the wrong rate |
| **Alert** | [Blockaid](https://x.com/blockaid_/status/2094317778719142172) · [thread](https://x.com/blockaid_/status/2094317956498850146) |

---

## TL;DR

Ankr sells a token for staked FLOW, called ANKRFLOW. One ANKRFLOW is worth about 1.2 FLOW. Ankr had an old way to buy it, "bond staking", and had paused it. But the contract had a second function for the same thing, for partner codes, and this one didn't check the pause. It sold one ANKRFLOW for only one FLOW. The attacker used it 54 times in one transaction, gave the cheap tokens to More Markets as collateral and borrowed all its **15,488,124 WFLOW**.

1. The attacker borrows 5,000 ANKRFLOW with a flash loan ([output.txt:458](output.txt)) and exchanges them for
   5,999.25 FLOW at the normal rate.
2. They call `stakeBondsWithCode()` with 5,000.5 FLOW and get **5,000.5 ANKRFLOW** ([output.txt:518](output.txt)). They repay
   the loan and keep 998.75 FLOW.
3. They repeat: mint at 1:1, sell for 1.2 FLOW. Each round gives 20% more. After about 50 rounds they have
   **7.64 million ANKRFLOW** ([output.txt:7150](output.txt)).
4. They deposit the tokens in More Markets and borrow WFLOW, mint again with it, deposit again and borrow the rest
   ([output.txt:7310](output.txt), [output.txt:7564](output.txt), [output.txt:7695](output.txt)).
5. They keep **9,819,641 FLOW**.

---

## Background

**Ankr** offers liquid staking on Flow EVM. You give FLOW, Ankr stakes it, and you get a token. There are two of them:

| Token | How it works | Value |
|---|---|---|
| `ANKRFLOW` (certificate) | your amount stays the same, the value of each token grows | 1 token ≈ **1.2 FLOW** |
| `aFLOWEVMb` (bond) | your amount grows, each token should be worth 1 FLOW | 1 token = 1 FLOW |

Each bond token is backed by ANKRFLOW inside its contract. `unlockShares()` changes bond tokens into ANKRFLOW.

A contract called the **ratio feed** says how many ANKRFLOW you get for 1 FLOW. For ANKRFLOW it says 0.8334, so 1 FLOW buys 0.8334
tokens ([output.txt:438](output.txt)).

**More Markets** is a lending market, a copy of Aave v3. ANKRFLOW and WFLOW are both "FLOW", so it allows loans of up to 97% of
the collateral's value ("MOST Mode").

---

## The vulnerable code

### 1. The normal function checks the pause

```solidity
function stakeBonds() external payable override nonReentrant
    bondStakingUnpaused                                    // ✅
{
    _stakeBonds(msg.sender, msg.value);
}
```
([LiquidTokenStakingPool.sol:124-132](sources/FlowStakingPool_213A15/ankr.com_contracts_earn_LiquidTokenStakingPool.sol#L124-L132))

### 2. The function with a partner code doesn't

```solidity
/// @dev Overrides LiquidTokenStakingPool#stakeBonds with additional param
function stakeBondsWithCode(bytes32 code) external payable override nonReentrant
{                                                          // ⚠️ no bondStakingUnpaused
    _stakeBonds(msg.sender, msg.value);
    emit ReferralCode(code);
}
```
([ReferralLiquidTokenStakingPool.sol:17-26](sources/FlowStakingPool_213A15/ankr.com_contracts_earn_extension_ReferralLiquidTokenStakingPool.sol#L17-L26))

### 3. The mint uses the rate of the wrong token

```solidity
function _stakeBonds(address staker, uint256 amount) internal {
    uint256 shares = _bearingToken.bondsToShares(amount);   // the bond token's rate: 1.0
    _stake(staker, amount, shares, true);                   // mints this many ANKRFLOW
```
([LiquidTokenStakingPool.sol:145-149](sources/FlowStakingPool_213A15/ankr.com_contracts_earn_LiquidTokenStakingPool.sol#L145-L149), [L162](sources/FlowStakingPool_213A15/ankr.com_contracts_earn_LiquidTokenStakingPool.sol#L162))

---

## Root cause

**A function that was paused could still be used through a second function.**

The bond product wasn't ready for use. No bond token existed, and the ratio feed had only a start value for it: exactly 1.0
([output.txt:512-515](output.txt)). With this value, 1 FLOW buys 1 ANKRFLOW. The correct number is 0.8334. While the product is
paused, this wrong value does no harm.

| | You pay | You get | Value |
|---|---:|---:|---:|
| Normal staking | 1 FLOW | 0.8334 ANKRFLOW | 1.00 FLOW |
| `stakeBondsWithCode()` | 1 FLOW | 1 ANKRFLOW | **1.20 FLOW** |

The attacker's 54 calls staked 51.99 million FLOW and created 51.99 million ANKRFLOW. These tokens were worth 62.4 million at the
normal rate. The difference of about 10.4 million wasn't backed by anything.

This explanation comes from the verified source code and the trace. We found no report by Ankr or More Markets.

### What is not the cause

- **The price in More Markets.** The oracle valued ANKRFLOW 20% higher than WFLOW ([output.txt:448-449](output.txt)). This looks
  suspicious, but it is correct: Ankr itself paid 5,999.25 FLOW for 5,000 ANKRFLOW in the same transaction
  ([output.txt:476-501](output.txt)).
- **The lending code.** The loan was 97% of the collateral's value, as the rules allow. The pool lost because the collateral
  was created too cheaply. A limit of 97% leaves only 3% for surprises, so the market had no protection.
- **The flash loan.** It was only 5,000 ANKRFLOW. It gave the attacker the first 998.75 FLOW, nothing more.

---

## Preconditions

- Bond staking is paused, but `stakeBondsWithCode()` works.
- The ratio feed says 1.0 for the bond token.
- Somebody buys ANKRFLOW for 1.2 FLOW. The Uniswap pool had 46.76 million WFLOW ([output.txt:464](output.txt)).
- A lending market accepts ANKRFLOW and has WFLOW to lend.

---

## Attack walkthrough

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from Uniswap | 5,000 ANKRFLOW | [output.txt:458](output.txt) |
| 2 | Exchange them at Ankr | 5,999.25 FLOW | [output.txt:476-501](output.txt) |
| 3 | **`stakeBondsWithCode()`**, then `unlockShares()` | 5,000.5 FLOW → **5,000.5 ANKRFLOW** | [output.txt:518](output.txt), [output.txt:562](output.txt) |
| 4 | Repay the flash loan | 5,000.5 ANKRFLOW | [output.txt:592](output.txt) |
| 5 | First round: mint 998.75 ANKRFLOW and sell them | 1,198.47 WFLOW | [output.txt:615](output.txt), [output.txt:728](output.txt) |
| 6 | Second round | 1,438.12 WFLOW | [output.txt:740](output.txt), [output.txt:853](output.txt) |
| 7 | … 50 sales in total. The Uniswap pool pays out almost all its WFLOW | | |
| 8 | Switch on "MOST Mode" (97%) | | [output.txt:7044](output.txt) |
| 9 | Deposit | 7,639,125.76 ANKRFLOW | [output.txt:7150](output.txt) |
| 10 | Borrow | 5,668,483.10 WFLOW | [output.txt:7310](output.txt) |
| 11 | Mint with this money and deposit | 5,668,483.10 ANKRFLOW | [output.txt:7488](output.txt), [output.txt:7564](output.txt) |
| 12 | Borrow the rest | 9,819,641.05 WFLOW | [output.txt:7695](output.txt) |

| Result | Amount |
|---|---:|
| WFLOW in More Markets before | 15,488,124.145 ([output.txt:452](output.txt)) |
| After | **0** |
| The attacker keeps | **9,819,641.048 FLOW** |
| More Markets keeps as collateral | 13,307,608.86 ANKRFLOW |

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant K as Ankr FlowStakingPool
    participant U as Uniswap pool
    participant M as More Markets

    loop about 50 rounds
        rect rgb(255,235,238)
        A->>K: stakeBondsWithCode(X FLOW)
        K-->>A: X ANKRFLOW, worth 1.2 X
        end
        A->>U: sell X ANKRFLOW
        U-->>A: 1.2 X WFLOW
    end
    A->>M: deposit 7.64M ANKRFLOW
    M-->>A: 5.67M WFLOW
    A->>K: mint 5.67M ANKRFLOW
    A->>M: deposit them
    M-->>A: the last 9.82M WFLOW
```

```mermaid
flowchart LR
    P["Bond staking is paused"] --> S1["stakeBonds()<br/>checks the pause"]
    P --> S2["stakeBondsWithCode()<br/>no check"]
    S1 --> R["Stop"]
    S2 --> N["1 FLOW buys 1 ANKRFLOW<br/>worth 1.2 FLOW"]

    style R fill:#c8e6c9,stroke:#2e7d32,stroke-width:2px
    style S2 fill:#ffcdd2,stroke:#c62828
    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Put the check into the shared function.** If `_stakeBonds()` itself checked the pause, no caller could forget it.
2. **Test a pause through every function.** List all functions that reach the paused code and call each of them.
3. **Never use a start value as a real rate.** If a token has no rate yet, the feed should `revert`.
4. **Check the rate when minting.** The value of the new tokens must not be higher than the money that came in.
5. **Lending markets: limit new collateral.** A supply cap would have stopped 13.3 million new tokens in one transaction. A loan limit
   of 97% is dangerous for a token that somebody else can mint.

---

## Fix

**Make `stakeBondsWithCode()` respect the bond-staking pause.** The referral entry point
`stakeBondsWithCode()` in Ankr's `FlowStakingPool` gets the `bondStakingUnpaused` modifier that
`stakeBonds()` already carries. Nothing else changes: no storage, no interface, no change to the
certificate path, the bonded token, the More Markets pool or its oracle.

```diff
     function stakeBondsWithCode(bytes32 code)
         external
         payable
         override
         nonReentrant
+        bondStakingUnpaused
     {
         _stakeBonds(msg.sender, msg.value);
         emit ReferralCode(code);
     }
```

**Why it stops the exploit.** The trace shows where the helper's 13.31M ANKRFLOW of collateral
comes from: 54 calls to `FlowStakingPool.stakeBondsWithCode()`, each followed by
`aFLOWEVMb.unlockShares()`. `_stakeBonds()` converts the staked FLOW into shares with
`aFLOWEVMb.bondsToShares()`, and the ratio feed returns **1e18** for the bonded token (which had
zero supply before the attack) against **~0.8334e18** for ANKRFLOW. So 1 FLOW mints 1 ANKRFLOW,
while ANKRFLOW's own `sharesToBonds()`, Ankr's unstake and the More Markets oracle all value
that share at ~1.2 FLOW. The helper recycles that 20% through the UniV3 pool, then posts freshly
minted ANKRFLOW in E-mode and borrows the whole WFLOW reserve. Ankr governance had already paused
bond staking (`EarnConfig.isBondStakingPaused()` is `true` at the fork block, and `stakeBonds()`
reverts), but `stakeBondsWithCode()`, documented as `stakeBonds()` with a referral code, skipped
the check. With the modifier, the helper's first `stakeBondsWithCode()` call, inside the UniV3
flash callback, reverts with `LiquidTokenStakingPool: bond staking is paused`. The whole
transaction unwinds: the `mFlowWFLOW` reserve keeps its 15,488,124.145 WFLOW, the helper gains no
FLOW, and no ANKRFLOW or aFLOWEVMb is minted.

**Provenance.** Derived. No Ankr or More Markets post-mortem, fix commit or patched redeploy
could be found (Blockaid's [alert](https://x.com/blockaid_/status/2094317778719142172) is the
only public analysis linked here). The fix follows from the verified Blockscout sources and the
trace. The ANKRFLOW oracle isn't at fault: the ~20% "premium" (3,290,659 vs 2,742,558) is ANKRFLOW's actual redemption
value at Ankr's ratio (1 / 0.8334 ≈ 1.2 FLOW per share), and the bonded wrap is where the mint
goes wrong: `stakeBondsWithCode()` mints shares at the bonded token's 1e18 ratio, and
`unlockShares()` hands them out 1:1 as ANKRFLOW. Making `BearingToken.ratio()` read the
certificate's ratio would also stop the cheap mint, but it would re-enable a bond product
governance had switched off, on a ratio we cannot confirm Ankr intended; we treat it as
hardening, not as the fix.

**Verified with Foundry.** The patched source
([patch/src/@ankr.com/contracts/earn/extension/ReferralLiquidTokenStakingPool.sol](patch/src/@ankr.com/contracts/earn/extension/ReferralLiquidTokenStakingPool.sol))
is compiled by [patch/build-runtime.mjs](patch/build-runtime.mjs) with the verified settings
(solc 0.8.16, optimizer 200 runs), after it checks that the unmodified sources reproduce the
on-chain `FlowStakingPool` implementation; the result
([patch/runtime/](patch/runtime/0x213a1525c30b86b9668a0c98fd177b3d3af1f5a6.hex)) is etched over
the implementation `0x213A…F5A6` behind the `FlowStakingPool` proxy.
[test/MoreMarkets_patch.sol](test/MoreMarkets_patch.sol) replays the live helper calldata against
both versions:

```bash
node patch/build-runtime.mjs <crypto-training site checkout>
_shared/run_poc.sh 2026-08-MoreMarkets_exp --match-path test/MoreMarkets_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsWflowReserve` (control, original code) | PASS: `mFlowWFLOW` reserve 15,488,124.145 → 0 WFLOW; helper +9,819,641.048 FLOW |
| `test_vulnerable_pausedBondStakeMintsUnderpricedShares` (control, original code) | PASS: `stakeBonds()` reverts as paused, yet `stakeBondsWithCode()` turns 1,000 FLOW into 1,000 ANKRFLOW worth 1,199.85 FLOW |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the helper call reverts (at `stakeBondsWithCode`: bond staking is paused); reserve stays 15,488,124.145 WFLOW, helper FLOW, ANKRFLOW and aFLOWEVMb supply unchanged |
| `test_patched_stakeBondsWithCodeHonorsPause` (functionality) | PASS: both bond entry points revert while bond staking is paused; the user keeps their FLOW |
| `test_patched_stakeCertsWithCodeStillWorks` (functionality) | PASS: 1,000 FLOW via `stakeCertsWithCode()` mints 833.437 ANKRFLOW, worth exactly 1,000 FLOW |

The EVM Playground above has no **Patched** mode for this page: its bundle carries no verified
source for any Flow EVM contract, so the patched `FlowStakingPool` can only be checked with the
Foundry test.

---

## How to reproduce

```bash
cd evm-hack-registry
# offline (anvil --load-state), after anvil_state.json is present:
_shared/run_poc.sh 2026-08-MoreMarkets_exp -vvvvv

# online archive fork (Flow EVM public RPC):
cd 2026-08-MoreMarkets_exp
FLOW_RPC_URL=https://mainnet.evm.nodes.onflow.org forge test --match-test testExploit -vvvvv
```

Fork block **76,986,327**. The test `vm.prank`s the attacker EOA into the already-deployed helper with the historical calldata.

Verified sources live under [sources/](sources/) (pulled from Flow Blockscout; Etherscan V2 does not list chainId 747).

---

*Reference: https://x.com/blockaid_/status/2094317778719142172*


## References

- https://x.com/blockaid_/status/2094518648123842712 (@blockaid_ secondary analysis)

- https://x.com/blockaid_/status/2094501380148920447 (@blockaid_ secondary analysis)
