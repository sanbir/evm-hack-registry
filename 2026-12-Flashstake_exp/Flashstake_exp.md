# Flashstake — burn pays the LP from the real token balance, then zeroes the stored FLASH reserve

> **Vulnerability classes:** vuln/defi/liquidity-accounting · vuln/logic/balance-vs-reserve-accounting · vuln/defi/reserve-manipulation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,677,834 (one block before the attack tx) and `[PASS] testExploit` plus `[PASS] testControl_StakeWithoutZeroedReserveNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | Attacker realized **1.361981547048134992 WETH**, **76.463405322879485259 DAI**, **305,200.299357180537909124 AMP**, **47,434.900969507338493299 XIO**, and **171,555.555222239036482829 FLASH** — every paired token of four Flashstake pools, ~2.35K USD. The seedless Playground nets the same WETH leg, 1.361981547048134992 WETH. |
| **Vulnerable contract** | Pool FLASH/WETH [`0xC9fc5a6007c9801ebae1813D4D03208C4E85be44`](https://etherscan.io/address/0xC9fc5a6007c9801ebae1813D4D03208C4E85be44#code). Same `Pool` code deployed for FLASH/DAI (`0x3E9cD70b91fB4C52075A3f2C0C5FE73B331f380D`), FLASH/AMP (`0x3D32867c030f601e3bFE3A1c86aECbf98a9B9a61`) and FLASH/XIO (`0x7aAa0bfC458bbd78A1e158Cf7501481005Eb337e`). |
| **Victim** | The liquidity providers of the four FLASH pools. FlashApp (the pool entry point) is [`0xb0aeae6E204Bd95911EaD25263d7078954fb7fB0`](https://etherscan.io/address/0xb0aeae6E204Bd95911EaD25263d7078954fb7fB0). |
| **Attack tx** | [`0x6e8d131704b2e173831aa9ced11bd083ec13e030cb7669730b93406f134543fe`](https://etherscan.io/tx/0x6e8d131704b2e173831aa9ced11bd083ec13e030cb7669730b93406f134543fe) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,677,834** (one block before the attack tx) / 2026-12-21 |

## TL;DR

Each Flashstake `Pool` keeps two stored numbers for pricing, `reserveFlashAmount` and `reserveAltAmount`, maintained separately from the pool's actual token balances (stakes and swaps mint FLASH into the pool and move the reserves without re-syncing to balances). But `burn()` — the liquidity-withdrawal path — pays the LP a share of the pool's *real* token balance and then subtracts the whole payment from the stored reserves:

```solidity
uint256 balanceFLASH = IERC20(FLASH_TOKEN).balanceOf(address(this)); // includes FLASH sent straight in
amountFLASH = liquidity.mul(balanceFLASH) / totalSupply;             // pays a share of the raw balance
...
calcNewReserveRemoveLiquidity(balanceFLASH, balanceALT);            // reserveFlashAmount -= amount paid
```

FLASH transferred directly to the pool lands in `balanceOf(pool)` but was never part of `reserveFlashAmount`. An LP who sends FLASH into the pool and then withdraws is paid a share of that FLASH too, and the entire payment is deducted from `reserveFlashAmount`. Sizing the direct transfer so the payout equals `reserveFlashAmount` drives the stored FLASH reserve to exactly **0** while `reserveAltAmount` still holds the other providers' tokens.

The stake payout is `getAPYStake(in) = in*fee*reserveAltAmount / (reserveFlashAmount*1000 + in*fee)`. With `reserveFlashAmount == 0` that is the whole `reserveAltAmount` for any input, so a stake of `1e-6` FLASH drains every paired token the pool holds. Per pool the attacker adds a sliver of liquidity, pushes FLASH into the pool, removes the liquidity (getting the FLASH back and zeroing the reserve), and stakes. The working capital is a no-fee Balancer flash loan of WETH and DAI; the AMP and XIO legs are Uniswap V2 flash swaps repaid in kind from the pools' payouts. The FLASH itself is bought from the WETH pool and returns with the stake payout — four pools emptied in one transaction.

Reproduction: `testExploit` reproduces all five token nets to the wei and asserts every pool is left with 0 paired token and a stored FLASH reserve of the 8,710 wei the stakes put in. `testControl_StakeWithoutZeroedReserveNoProfit` makes the same `1e-6` FLASH stake against the WETH pool *without* first zeroing its reserve and takes 0 WETH, isolating the reserve-zeroing step as the entire source of the drain.

## The call

```solidity
function burn(address to) private lock returns (uint256 amountFLASH, uint256 amountALT) {
    uint256 balanceFLASH = IERC20(FLASH_TOKEN).balanceOf(address(this)); // @> raw balance, includes stray FLASH
    uint256 balanceALT = IERC20(token).balanceOf(address(this));
    uint256 liquidity = balanceOf[address(this)];

    amountFLASH = liquidity.mul(balanceFLASH) / totalSupply;             // @> pays out of the raw balance
    amountALT = liquidity.mul(balanceALT) / totalSupply;
    ...
    IERC20(FLASH_TOKEN).safeTransfer(to, amountFLASH);
    IERC20(token).safeTransfer(to, amountALT);

    balanceFLASH = balanceFLASH.sub(IERC20(FLASH_TOKEN).balanceOf(address(this)));
    balanceALT = balanceALT.sub(IERC20(token).balanceOf(address(this)));

    calcNewReserveRemoveLiquidity(balanceFLASH, balanceALT);            // @> reserveFlashAmount -= amount paid -> 0
}
```

Because the payout and the reserve deduction are both driven by the raw token balance, FLASH an attacker pushes into the pool is handed back to them *and* taken off `reserveFlashAmount`. The reserve the stake formula divides by goes to zero, and the next stake is paid the entire paired reserve.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as Balancer
    participant P as Pool
    participant F as FlashProtocol
    A->>B: flash loan WETH and DAI no fee
    A->>P: buy most of the pool FLASH
    A->>P: add a sliver of liquidity
    A->>P: send FLASH straight into the pool
    A->>P: remove liquidity burn pays from balance
    Note over P: reserveFlashAmount drops to 0
    A->>F: stake 1e-6 FLASH
    F->>P: getAPYStake pays the whole alt reserve
    A->>B: repay the flash loan and keep the profit
```

## Fix

**Pay the LP its share of the stored reserves, not the raw token balance, and reduce the reserves by exactly what was paid.** The `Pool.burn` payout and the reserve deduction both read `balanceOf(address(this))`, which an attacker can inflate by sending FLASH straight to the pool. Computing the payout from `reserveFlashAmount` / `reserveAltAmount` instead means stray tokens are never paid out and never subtracted from the reserves, so the reserve can no longer be forced to zero. The storage layout, the interface and every other path stay as they are.

```diff
     function burn(address to) private lock returns (uint256 amountFLASH, uint256 amountALT) {
-        uint256 balanceFLASH = IERC20(FLASH_TOKEN).balanceOf(address(this));
-        uint256 balanceALT = IERC20(token).balanceOf(address(this));
         uint256 liquidity = balanceOf[address(this)];

-        amountFLASH = liquidity.mul(balanceFLASH) / totalSupply;
-        amountALT = liquidity.mul(balanceALT) / totalSupply;
+        // Pay the LP its share of the STORED reserves, not the raw token balance: the raw balance
+        // can include FLASH transferred straight into the pool, which is not part of the reserves.
+        amountFLASH = liquidity.mul(reserveFlashAmount) / totalSupply;
+        amountALT = liquidity.mul(reserveAltAmount) / totalSupply;

         require(amountFLASH > 0 && amountALT > 0, "Pool:: INSUFFICIENT_LIQUIDITY_BURNED");

         _burn(address(this), liquidity);

         IERC20(FLASH_TOKEN).safeTransfer(to, amountFLASH);
         IERC20(token).safeTransfer(to, amountALT);

-        balanceFLASH = balanceFLASH.sub(IERC20(FLASH_TOKEN).balanceOf(address(this)));
-        balanceALT = balanceALT.sub(IERC20(token).balanceOf(address(this)));
-
-        calcNewReserveRemoveLiquidity(balanceFLASH, balanceALT);
+        // Reduce the reserves by exactly what was paid, so stray tokens never corrupt the accounting.
+        calcNewReserveRemoveLiquidity(amountFLASH, amountALT);
     }
```

**Why it stops the exploit.** The drain needs `removeLiquidityInPool` to pay the attacker the FLASH they pushed into the pool and to deduct it from `reserveFlashAmount`, taking the stored reserve to 0. With the payout computed from `reserveFlashAmount`, the extra FLASH sitting in the balance is neither paid out nor deducted: it stays in the pool as a donation, `reserveFlashAmount` only drops by the LP's fair share, and it never reaches zero. The PoC's `require(pool.reserveFlashAmount() == 0, "reserve not zeroed")` fails, the stake's `getAPYStake` stays bounded (a `1e-6` FLASH stake pays essentially nothing, exactly as the negative-control test shows), and the whole transaction unwinds. The intended liquidity-withdrawal behaviour is unchanged for honest LPs, whose reserves and balances stay in step.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136152398267871354). The `Pool` source is verified on Etherscan (solc 0.7.4, optimizer 200 runs); no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Flashstake_exp -vv
```

`testExploit` asserts the five token nets to the wei (1.362 WETH, 76.46 DAI, 305,200 AMP, 47,434 XIO, 171,555 FLASH) and that every pool is left with 0 paired token and a stored FLASH reserve of 8,710 wei. `testControl_StakeWithoutZeroedReserveNoProfit` makes the same dust stake against the WETH pool without first zeroing its reserve and asserts the attacker takes no WETH, isolating the reserve-zeroing burn as the sole source of the profit.
