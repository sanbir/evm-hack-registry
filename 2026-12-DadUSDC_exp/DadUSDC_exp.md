# DadUSDC — a six-digit share price rounded down on burn lets a flash-loaned stake redeem more USDC than it paid

> **Vulnerability classes:** vuln/defi/share-price-rounding · vuln/math/precision-loss · vuln/defi/flash-loan-amplified-rounding
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,710,143 (the parent of the first preparation tx) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **4,393.20 USDC** drained from the DAD USDC vault — **99.85% of the vault** (it held 4,399.94 USDC before the attack). This PoC derives its own amounts and takes **4,393.205732 USDC**, 0.002393 USDC more than the on-chain 4,393.203339; every lost unit becomes attacker profit and the share supply is unchanged. |
| **Vulnerable contract** | DAD USDC vault [`0xe3a6c116bee3aa23431dbe35d9182338ca4e6bfc`](https://etherscan.io/address/0xe3a6c116bee3aa23431dbe35d9182338ca4e6bfc) — a diamond proxy. `stake()` on facet [`0x5f3D9Ca3663Ac5eef94bF881d1A591A2995957bD`](https://etherscan.io/address/0x5f3d9ca3663ac5eef94bf881d1a591a2995957bd) and `unstake()` on facet [`0xB013d9D3290D2B0c1B8E972057250016715f5818`](https://etherscan.io/address/0xb013d9d3290d2b0c1b8e972057250016715f5818) both compute shares with a rounded-down six-digit price (facets **not verified**) |
| **Share token** | DAD USDC [`0xf2ed604E0AC3a52b81EEA7327F2196eC9474BF29`](https://etherscan.io/address/0xf2ed604e0ac3a52b81eea7327f2196ec9474bf29) ("DAD USDC", not verified) |
| **Attacker** | [`0x4f1d752bd716c498f7ea3fd404001c8888ac1de2`](https://etherscan.io/address/0x4f1d752bd716c498f7ea3fd404001c8888ac1de2) · attack contract [`0xb3b637ccb6a19df9045028500c296de98459a31d`](https://etherscan.io/address/0xb3b637ccb6a19df9045028500c296de98459a31d) |
| **Attack tx** | [`0x0f76f21292a8ca35348898cfb52b2385993de30d5884d9534e82e2f8d77f4ce5`](https://etherscan.io/tx/0x0f76f21292a8ca35348898cfb52b2385993de30d5884d9534e82e2f8d77f4ce5) (preceded by 17 preparation txs) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,710,143** (parent of the first preparation tx) / 2026-12-25 |

## TL;DR

The DAD USDC vault turns USDC into shares through two steps, and **both round down**:

```
stableCoinPrice()         = totalSupply * 1e6 / totalDeposit       // 1e6 because USDC has 6 decimals
calculatePoolTokens(usdc) = usdc * stableCoinPrice() / 1e6
```

`stake(usdc)` mints `calculatePoolTokens(usdc)` shares and `unstake(usdc)` burns `calculatePoolTokens(usdc)` shares. Rounding down is the right direction when minting — the vault keeps the dust — but it is the **wrong** direction when burning: the staker burns fewer shares than the USDC they take out is worth. Worse, the intermediate price has only **six digits**. When it falls one tick, say from 968,411 to 968,410, one share redeems about a millionth more USDC, and a millionth of a 560 million USDC stake is ~578 USDC.

That price can be pushed down **by staking**. Write `k` for the price and `rem` for the remainder, so `totalSupply * 1e6 = k * totalDeposit + rem`. A stake of `a` mints `a * k / 1e6` shares and drops the fraction `frac = a * k % 1e6`; afterwards `totalSupply * 1e6 = k * totalDeposit + rem - frac`. If `frac > rem` the price becomes `k - 1`, and unstaking the same shares now pays out more units than went in. The attacker first sends **1,688 tiny preparation stakes** (95 units each, in 17 transactions, for about 0.16 USDC of their own money) to shrink `rem` from 1,686,398,842 down to 10,882 so a single large stake can cross a price boundary. Then, inside one transaction, they flash-mint **500M DAI** from Maker, swap it for 500M USDC through the Maker PSM (no fee), and flash-borrow **60M USDC** from Morpho — **560M USDC of working capital**. They run **46 rounds**: stake ~560M USDC to nudge the price down one tick, then unstake slightly more for exactly the shares just minted. The other holders' share counts never change while their USDC shrinks, so `k` climbs each round and the gain shrinks from 578.26 USDC to 1.02 USDC. Maker and Morpho are repaid in the same transaction, leaving the vault emptied of 99.85% of its USDC.

## The call

`stake` and `unstake` both run the balance through the same two rounding-down divisions. The price carries only six digits, and the burn rounds the share count the same way the mint does (reconstructed from the unverified facet bytecode):

```solidity
// DAD USDC vault — price and share math (reconstructed from the facet bytecode):

function stableCoinPrice() public view returns (uint256) {
    return totalSupply * 1e6 / totalDeposit;   // @> only six digits, rounded DOWN: one tick is worth ~1e-6
}

function calculatePoolTokens(uint256 usdc) public view returns (uint256) {
    return usdc * stableCoinPrice() / 1e6;     // @> rounds DOWN a second time
}

function stake(uint256 usdc) external returns (uint256 shares) {
    shares = calculatePoolTokens(usdc);        // mint rounds shares DOWN — correct, the vault keeps the dust
    totalDeposit += usdc;
    totalSupply  += shares;
    // the dropped fraction `usdc * price % 1e6` pulls totalSupply*1e6 below k*totalDeposit;
    // once it crosses a boundary (frac > rem) the next stableCoinPrice() is k - 1   // @> the stake nudges the price
}

function unstake(uint256 usdc) external returns (uint256 shares) {
    shares = calculatePoolTokens(usdc);        // @> burn ALSO rounds shares DOWN — now against the vault
    totalDeposit -= usdc;
    totalSupply  -= shares;
    // pays out `usdc` for `shares` burned; at the lowered price the same shares are worth more USDC
}
```

Because a stake lowers the price by a tick and the burn rounds the share count down instead of up, a round that mints shares at price `k` and burns exactly those shares at price `k - 1` hands the staker the USDC difference for free.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant K as Maker flash
    participant P as Maker PSM
    participant M as Morpho flash
    participant V as DAD USDC vault
    loop 1,688 preparation stakes (17 txs, ~0.16 USDC)
        A->>V: stake 95 units — mints 91 shares, shrinks remainder
    end
    A->>K: flash mint 500M DAI
    K-->>A: 500M DAI
    A->>P: buyGem — 500M DAI to 500M USDC (no fee)
    A->>M: flash loan 60M USDC
    M-->>A: 60M USDC (560M capital)
    loop 46 rounds
        A->>V: stake ~560M USDC — frac > rem, price k drops one tick
        A->>V: unstake slightly more for the same shares — vault overpays
    end
    A->>P: sellGem — 500M USDC back to DAI
    A->>M: repay 60M USDC
    A->>K: repay 500M DAI
```

## Fix

**Round the share count in the vault's favour on burn, and stop using a six-digit price.** Two independent defenses each stop this:

1. On `unstake`, round the shares burned **up** (equivalently, round the USDC paid out **down**), so a redemption never returns more USDC than the burned shares are worth at the current price. The vault keeps the rounding dust instead of handing it to the staker.
2. Carry the price at far higher precision than six digits. A one-unit move in an 18-digit price is negligible, so a single stake can no longer nudge the price by an economically meaningful tick.

```diff
 function stableCoinPrice() public view returns (uint256) {
-    return totalSupply * 1e6 / totalDeposit;              // six digits — one tick is worth ~1e-6
+    return totalSupply * 1e18 / totalDeposit;             // carry 18 digits so a one-unit tick is negligible
 }

 function unstake(uint256 usdc) external returns (uint256 shares) {
-    shares = usdc * stableCoinPrice() / PRICE_UNIT;       // rounds shares DOWN — the vault overpays
+    // burn rounds the share count UP: the vault never pays out more USDC than the shares are worth
+    shares = Math.ceilDiv(usdc * stableCoinPrice(), PRICE_UNIT);
     totalDeposit -= usdc;
     totalSupply  -= shares;
 }
```

**Why it stops the exploit.** Each round only profits because the same shares are minted at price `k` and burned at price `k - 1`, and because the burn rounds the share count down so the vault surrenders the fraction. Rounding the burned shares up removes the second half entirely: `unstake` can never return more USDC than the shares burned are worth, so a mint-then-burn round can at best break even. Carrying the price at 18 digits removes the first half: a single 560M USDC stake can no longer move the price by a tick that redeems a meaningful amount, so even residual asymmetry has nothing to harvest. With either fix the 46-round loop nets zero (minus flash-loan and gas cost) and the vault keeps its USDC.

> **Provenance.** The vault is a diamond proxy and neither the `stake()`/`unstake()` facets nor the DAD USDC share token are verified on Etherscan, so the Solidity above is a reconstruction of the vulnerable price-and-share step and the recommended patch, not source the project is known to have shipped. The PoC calls the live `stake` and `unstake` on the real mainnet facets and reproduces the loss without relying on any reconstructed source.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-DadUSDC_exp -vv
```

`testExploit` sends the 1,688 preparation stakes and then the 46-round flash-loan attack (Maker 500M DAI → PSM → Morpho 60M USDC), and asserts the vault loss equals the attacker's profit at **4,393.205732 USDC** — 0.002393 USDC more than the on-chain 4,393.203339 — with the share supply unchanged, no share created or destroyed.
