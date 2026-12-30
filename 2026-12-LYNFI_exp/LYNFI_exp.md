# LYNFI — a permissionless MasterChef `migrate()` reprices stakers' LP into attacker-seeded pairs

> **Vulnerability classes:** vuln/access-control/permissionless-migrate · vuln/defi/lp-migration-count-check-not-value · vuln/defi/first-mint-price-skew
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,703,016 (the parent of the attack block) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **0.530866510445067469 ETH + 550.038086 USDT + 0.184396644988300343 UNI** (~0.53 ETH + 550 USDT + 0.18 UNI), taken out of the stakers' migrated LP. The victim chef's pool-1 LP fell from **1.170 WETH** of underlying to **0.621 WETH**, and its pool-0 LP from **1,108.91 USDT** to **558.87 USDT**; the attacker's gains equal the on-chain transfers to the wei. |
| **Vulnerable contract** | LYNFI MasterChef (a SushiSwap MasterChef fork) [`0xDF8b5A14E222ce0E3B8b83c4fEa40fecD1F8Ae2B`](https://etherscan.io/address/0xdf8b5a14e222ce0e3b8b83c4fea40fecd1f8ae2b) — its `migrate(pid)` is public and only checks the LP **token count** after migration, never the value it redeems for |
| **Attacker** | [`0x33c69dc86dd4c94a4aad694dfee54e9d3012c123`](https://etherscan.io/address/0x33c69dc86dd4c94a4aad694dfee54e9d3012c123) · attack contract [`0xf8cc751b1b37af5d33c7aea5298b29c316f82f66`](https://etherscan.io/address/0xf8cc751b1b37af5d33c7aea5298b29c316f82f66) |
| **Attack tx** | [`0xa767b7e1f4be1afef9237d2bd44d0be3b22fdf5d45e99451e558f6b4ba589a53`](https://etherscan.io/tx/0xa767b7e1f4be1afef9237d2bd44d0be3b22fdf5d45e99451e558f6b4ba589a53) (block 26,703,017) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,703,016** (parent of the attack block) / 2026-12-24 |

## TL;DR

The LYNFI MasterChef is a SushiSwap MasterChef fork whose `migrate(pid)` has **no `onlyOwner`**. It hands the chef's whole LP balance of a pool to a migrator, which burns the Uniswap V2 LP at the market price and mints LP of the same pair in a **new factory** — and the chef's only sanity check is that the LP **amount** it holds afterwards equals the amount it held before. LP token count is not value: if the LP is re-minted into a pair whose price has been skewed, the same count of LP tokens now redeems for far less underlying.

The new factory's pairs did not exist yet, and whoever makes a pair's **first mint sets its price**. The factory lets only its own `migrator()` make that first mint — but that migrator belongs to a **sister MasterChef** whose `migrate(pid)` is public too and whose pools 0 and 1 are the same two Uniswap V2 pairs. So the attacker, in one transaction seeded with 0.00002 ETH, first routes dust LP through the sister chef to create each new pair at ~2x the market price of its `token1`, then flash-borrows WETH + USDT from Balancer and UNI from Aave, adds liquidity to each skewed pair, and calls the victim's `migrate(1)` and `migrate(0)`. The stakers' Uniswap LP is burned at the market price and re-minted into the skewed pairs, where about half of its WETH and half of its USDT counts for nothing and is shared with the attacker's co-mingled LP. The attacker sizes its liquidity so the LP minted to the chef equals the old LP count to the wei — passing the only check — then burns its own LP, which pays out more than it put in, repays the loans, and keeps 0.5309 ETH + 550.04 USDT + 0.1844 UNI.

## The call

The chef's `migrate()` is public and validates only the LP token count, not the underlying it stands for:

```solidity
// LYNFI MasterChef — a SushiSwap MasterChef fork
IMigratorChef public migrator;

function migrate(uint256 _pid) public {                  // @> public: anyone can trigger the migration
    require(address(migrator) != address(0), "migrate: no migrator");
    PoolInfo storage pool = poolInfo[_pid];
    IERC20 lpToken = pool.lpToken;
    uint256 bal = lpToken.balanceOf(address(this));      // the whole pool's staked LP
    lpToken.approve(address(migrator), bal);
    IERC20 newLpToken = migrator.migrate(lpToken);       // @> hands ALL of the pool's LP to the migrator
    require(bal == newLpToken.balanceOf(address(this)),  // @> checks LP COUNT only — never the token value it redeems for
            "migrate: bad");
    pool.lpToken = newLpToken;
}
```

The migrator burns the old Uniswap LP at the market price and re-mints into a pair in the new factory — a pair the attacker had already seeded at a skewed price, so the equal-count LP is worth half:

```solidity
// Migrator: burn old Uniswap V2 LP at MARKET price, mint same-pair LP in the NEW factory
function migrate(IUniswapV2Pair orig) external returns (IUniswapV2Pair newPair) {
    orig.burn(address(this));                            // token0, token1 at the honest market price
    newPair = ILYNFIFactory(NEW_FACTORY).getPair(orig.token0(), orig.token1());
    IERC20(orig.token0()).transfer(address(newPair), bal0);
    IERC20(orig.token1()).transfer(address(newPair), bal1);
    newPair.mint(msg.sender);                            // @> minted into a pair the attacker FIRST-MINTED at ~2x price
}

// New factory: only its own migrator() may create and first-mint a pair...
// ...but migrator() is the SISTER MasterChef's migrator, and the sister chef's
// migrate(pid) is ALSO public, with pools 0/1 = the same two Uniswap V2 pairs — so
// the attacker seeds each new pair's first mint, and its price, for a few wei of dust. // @>
```

Because the first mint sets the reserve ratio, the attacker overprices each pair's `token1` to ~2x market (≈679 UNI per WETH vs 350; ≈0.0013 WETH per USDT vs 0.00065). When the stakers' LP is re-minted there, the minority-priced side is effectively discarded and shared with the attacker's co-mingled liquidity.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant SC as Sister chef
    participant NF as New factory
    participant U as Uniswap V2 pairs
    participant VC as Victim chef
    participant FL as Balancer / Aave
    A->>U: mint dust LP (2 wei token1), send to sister chef
    A->>SC: migrate(pid) — public
    SC->>NF: create pair and first mint from the burned dust
    Note over NF: new pair priced ~2x market (token1 overpriced)
    A->>FL: flash loan 107.85 WETH and 69308.99 USDT and 12293.42 UNI
    A->>NF: add liquidity at the skewed price
    A->>VC: migrate(1), migrate(0) — public
    VC->>U: burn stakers' LP at MARKET price
    VC->>NF: mint new LP == old LP count (the only check)
    Note over NF: ~half the stakers' WETH / USDT now backs the attacker's LP
    A->>NF: burn attacker LP — pays out more than was put in
    A->>FL: repay loans — keep 0.5309 ETH and 550.04 USDT and 0.1844 UNI
```

## Fix

**Gate the migration, and check the preserved value rather than the LP count.** Two independent defenses each stop this:

1. Make `migrate()` permissioned (`onlyOwner`/governance), so an attacker cannot run the whole sequence in one transaction against a pair they have just seeded.
2. Require the migration to preserve the **underlying token amounts** the pool's LP redeems for — not just the LP token count — and refuse to migrate into a freshly created pair whose reserves the caller set.

```diff
-function migrate(uint256 _pid) public {
+function migrate(uint256 _pid) public onlyOwner {                      // permission the migration
     require(address(migrator) != address(0), "migrate: no migrator");
     PoolInfo storage pool = poolInfo[_pid];
     IERC20 lpToken = pool.lpToken;
     uint256 bal = lpToken.balanceOf(address(this));
+    (uint256 oldA, uint256 oldB) = _underlying(lpToken, bal);          // value BEFORE
     lpToken.approve(address(migrator), bal);
     IERC20 newLpToken = migrator.migrate(lpToken);
-    require(bal == newLpToken.balanceOf(address(this)), "migrate: bad");
+    uint256 newBal = newLpToken.balanceOf(address(this));
+    (uint256 newA, uint256 newB) = _underlying(newLpToken, newBal);    // value AFTER
+    require(newA >= oldA && newB >= oldB, "migrate: value lost");       // preserve underlying, not LP count
     pool.lpToken = newLpToken;
 }
```

**Why it stops the exploit.** The drain needs the stakers' LP to redeem for ~half its tokens after migration while the LP token count is unchanged. Requiring the underlying `token0`/`token1` amounts to be preserved makes the value-halving migration revert, because the LP minted into the skewed pair redeems for far less than the old pool held. Gating `migrate()` behind the owner independently removes the permissionless trigger the attacker chained together with the equally-public sister-chef seeding to run the entire attack in a single transaction.

> **Provenance.** The MasterChef, its migrator, the new factory and the sister chef are **verified** on Etherscan (the `#code` links in the PoC header). The Solidity above is a faithful reconstruction of the SushiSwap-MasterChef-fork `migrate` path and the migrator/first-mint trust described in the on-chain analysis, not a verbatim copy of the deployed source. The PoC drives the live contracts and reproduces the loss to the wei.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-LYNFI_exp -vv
```

`testExploit` starts the attack contract with 0.00002 ETH, seeds both new pairs through the sister chef, flash-borrows WETH + USDT from Balancer and UNI from Aave, and forces the victim's `migrate(1)` and `migrate(0)`. It asserts the attacker's gains equal the on-chain transfers to the wei — `ethProfit` **530,866,510,445,067,469** (0.530866510445067469 ETH), `usdtProfit` **550,038,086** (550.038086 USDT), `uniProfit` **184,396,644,988,300,343** (0.184396644988300343 UNI) — and that the chef's migrated LP was halved: `pool1WethAfter` **621,038,874,859,668,252** (0.621038874859668252 WETH) and `pool0UsdtAfter` **558,872,229** (558.872229 USDT).
