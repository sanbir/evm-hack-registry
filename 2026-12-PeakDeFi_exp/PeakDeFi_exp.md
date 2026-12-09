# PeakDeFi — referral commission paid on a deposit-inflated weight snapshotted at the current block

> **Vulnerability classes:** vuln/logic/snapshot-weight · vuln/defi/referral-commission
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Ethereum mainnet at block 26,556,846 and `[PASS] testExploit` plus `[PASS] testNegativeControl_NoDepositNoCommission`.

---

## Key info

| | |
|---|---|
| **Loss** | **~$33.8K** of cycle-19 referral commission drained from the fund. The attacker kept **15,218.952321 USDC** plus **1.068324894159664321 ETH**; the other ~16,909.947024 USDC went to the protocol's own commission wallet, not the attacker |
| **Fund** | PeakDeFiFund [`0x07cDB44fA1E7eCEb638c12A3451A3Dc9CE1400e4`](https://etherscan.io/address/0x07cDB44fA1E7eCEb638c12A3451A3Dc9CE1400e4), referral logic (Logic3) [`0x2fc252886160b638a235dc656ad69ae52efa5d5f`](https://etherscan.io/address/0x2fc252886160b638a235dc656ad69ae52efa5d5f) |
| **Example tx** | [`0xf73b9bd1eadcbbe58695b1bf2ec84a27c360ef3bb94d58e30e6570e21f07aef7`](https://etherscan.io/tx/0xf73b9bd1eadcbbe58695b1bf2ec84a27c360ef3bb94d58e30e6570e21f07aef7) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,556,846** / 2026-12-02 |

## TL;DR

PeakDeFi pays a referrer a share of a cycle's referral commission pool, weighted by its referral-token balance at the block that closed that cycle's Manage phase:

```
commission(cycle) = totalCommissionOfCycle(cycle)
                    * balanceOfAt(referrer, managePhaseEndBlock(cycle))
                    / totalSupplyAt(managePhaseEndBlock(cycle))
```

`nextPhase()` is public and sets `managePhaseEndBlock(cycle) = block.number` at the instant it closes the Manage phase. So for a cycle closed in the current block, the weight snapshot *is* the current block. `depositUSDC(amount, referrer)` mints the caller-chosen referrer its referral-token weight in that same block, and MiniMe `balanceOfAt`/`totalSupplyAt` read the live, post-deposit values. A 50,000,000 USDC deposit mints the referrer about 99.9995% of the referral supply at the just-closed cycle's snapshot, so redeeming that cycle pays it essentially the whole commission pool. `withdrawUSDC` then burns the weight, so it existed only for the redemption.

Every leg is permissionless: `nextPhase` (time-gated only), a zero-fee Morpho Blue flash loan for the 50M working capital, `depositUSDC` with a caller-chosen referrer, `peakReferralRedeemCommissionForCycle` (gated only by the Intermission phase that `nextPhase` just entered and a not-yet-redeemed flag), and `withdrawUSDC`. The referrer auto-registers in PeakReward and the level-0 commission stake requirement is 0, so no role, stake or whitelist is needed, and PeakReward pays because the fund itself is the signer.

A fresh referrer that never makes the flash-loan deposit holds no weight at the snapshot, so redeeming cycle 19 pays it zero.

## The call

```solidity
// PeakDeFiLogic3.nextPhase() — public, time-gated only:
_managePhaseEndBlock[cycleNumber] = block.number; // @> VULN: snapshot block = now

// PeakDeFiLogic3.peakReferralCommissionOfAt(referrer, cycle):
_commission = peakReferralTotalCommissionOfCycle(cycle)
    .mul(peakReferralToken.balanceOfAt(referrer, managePhaseEndBlock(cycle)))
    .div(peakReferralToken.totalSupplyAt(managePhaseEndBlock(cycle)));
```

## Diagrams

```mermaid
sequenceDiagram
    participant E as Exploit
    participant F as PeakDeFi fund
    participant M as Morpho Blue
    participant R as PeakReward
    participant U as Uniswap V3
    E->>F: nextPhase() closes cycle 19, snapshot block = now
    M->>E: flash-loan 50M USDC
    E->>F: depositUSDC(50M, referrer) mints the referrer the weight at the snapshot
    E->>F: peakReferralRedeemCommissionForCycle(19)
    F->>R: payCommission for cycle 19
    R->>E: pay the referrer 16909.947023 USDC, forwarded to Exploit
    E->>F: withdrawUSDC(50M) burns the weight and returns the principal
    E->>U: swap 1690.994702 USDC to WETH and unwrap to ETH
    E->>M: repay 50M USDC
```

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PeakDeFi_exp -vv
```

`testExploit` asserts the attacker nets between 15,000 and 15,500 USDC and between 1 and 1.1 ETH from a fresh address with no prior protocol relationship. `testNegativeControl_NoDepositNoCommission` asserts that redeeming cycle 19 from a fresh referrer that never deposited pays nothing.
