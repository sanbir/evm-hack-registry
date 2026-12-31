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

**Restrict MasterChef.migrate() to the owner.** `migrate()` gets the contract's existing `onlyOwner` modifier, and the comment above it is corrected. Nothing else changes: the function body, the storage layout, the constructor and the external interface are the same.

```diff
-    // Migrate lp token to another lp contract. Can be called by anyone. We trust that migrator contract is good.
-    function migrate(uint256 _pid) public {
+    // Migrate lp token to another lp contract. Can only be called by the owner.
+    function migrate(uint256 _pid) public onlyOwner {
         require(address(migrator) != address(0), "migrate: no migrator");
         PoolInfo storage pool = poolInfo[_pid];
         IERC20 lpToken = pool.lpToken;
         uint256 bal = lpToken.balanceOf(address(this));
         lpToken.safeApprove(address(migrator), bal);
         IERC20 newLpToken = migrator.migrate(lpToken);
         require(bal == newLpToken.balanceOf(address(this)), "migrate: bad");
         pool.lpToken = newLpToken;
     }
```

**Why it stops the exploit.** The attack works only if the attacker triggers the migration itself, in the same transaction in which it has seeded the new pairs at a skewed price and added liquidity sized so that the chef is minted exactly its old LP count. With `onlyOwner`, the attack contract's `migrate(1)` reverts with `Ownable: caller is not the owner` before the chef approves any LP. The revert unwinds the Aave and Balancer flash loans and the pair seeding, so the chef still holds its Uniswap V2 LP, worth what it was (pool 1: 1.170039896752161103 WETH of underlying, pool 0: 1,108.912349 USDT), and the attacker receives nothing.

**What the patch leaves alone.** The LP-count check (`bal == newLpToken.balanceOf(address(this))`) is unchanged. Comparing the token amounts the pool's LP redeems for before and after the migration, instead of the LP count, is a second, independent defence; it is a larger change and is not part of this minimal patch. Without it the owner still has to look at the target pair before migrating into one that somebody else has already created. The sister MasterChef is a separate contract with the same public `migrate()` and is not patched: the new pairs can still be seeded through it, but a stranger can no longer push this chef's stakers into them.

**Provenance.** Derived: no LYNFI post-mortem, fix commit or patched redeploy was found (web search for the incident and for the MasterChef address). Of the four functions that change a pool's configuration (`add`, `set`, `setMigrator`, `migrate`), `migrate` is the only one without `onlyOwner`, so the fix uses the contract's own modifier. The public `migrate()` and its comment ("Can be called by anyone. We trust that migrator contract is good.") are in the verified source. That trust assumes the chef's migrator makes each new pair's first mint and receives exactly the old LP amount. It could not here: the new factory's `migrator()` is the sister chef's Migrator, not this chef's, so this chef's migration can only mint into a pair that someone else has already created and priced. The snippets in *The call* are condensed from the verified source (the deployed code calls `safeApprove`, for example); the diff above is against the verified `MasterChef.sol`, which recompiles to the deployed bytecode. The added modifier reads the chef's owner (storage slot 0), which the attack never touches and the offline fork state therefore lacks; the test and the Playground set it to its real value at the fork block, `0xFe955208dDE41C3CE8FAE4ad0c017b7f0bC5188c` (`cast storage` at block 26,703,016).

**Verified with Foundry.** The patched source ([patch/src/MasterChef.sol](patch/src/MasterChef.sol)) is compiled with the on-chain contract's exact settings (solc 0.6.12) and etched over the chef at the fork block ([patch/runtime/](patch/runtime/0xdf8b5a14e222ce0e3b8b83c4fea40fecd1f8ae2b.hex)). `vm.etch` replaces only the code, so the chef's storage is preserved. [test/LYNFI_patch.sol](test/LYNFI_patch.sol) runs the Playground exploit against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-LYNFI_exp --match-path test/LYNFI_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_migrateHalvesStakersLp` (control, original code) | PASS: the attacker is sent 0.530886510445067469 ETH (0.00002 of it is the ETH the attack started with), 550.038086 USDT and 0.184396644988300343 UNI; the chef keeps its LP count, but pool 1 falls from 1.170039896752161103 to 0.621038874859668252 WETH and pool 0 from 1,108.912349 to 558.872229 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Ownable: caller is not the owner`; the attacker gains 0 ETH, 0 USDT and 0 UNI; both pools still hold their Uniswap V2 LP with the same underlying; no pair exists in the new factory |
| `test_patched_ownerCanStillMigrate` (functionality) | PASS: with the new factory's `migrator()` pointed at this chef's Migrator, the owner migrates both pools. Each pool keeps its LP count, now the whole supply of the new pair, and its underlying stays within 0.01% (pool 1: 1.170037301815511924 WETH and 409.780646479819398592 UNI; pool 0: 1,108.910315 USDT and 0.718171991614355105 WETH) |
| `test_patched_strangerCannotMigrate` (functionality) | PASS: `migrate(1)` and `migrate(0)` from any other address revert with `Ownable: caller is not the owner`, even in the configuration where the owner's migration succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** lands on `migrate()` in the chef's `MasterChef.sol`, where the added `onlyOwner` rejects the attack contract.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-LYNFI_exp -vv
```

`testExploit` starts the attack contract with 0.00002 ETH, seeds both new pairs through the sister chef, flash-borrows WETH + USDT from Balancer and UNI from Aave, and forces the victim's `migrate(1)` and `migrate(0)`. It asserts the attacker's gains equal the on-chain transfers to the wei — `ethProfit` **530,866,510,445,067,469** (0.530866510445067469 ETH), `usdtProfit` **550,038,086** (550.038086 USDT), `uniProfit` **184,396,644,988,300,343** (0.184396644988300343 UNI) — and that the chef's migrated LP was halved: `pool1WethAfter` **621,038,874,859,668,252** (0.621038874859668252 WETH) and `pool0UsdtAfter` **558,872,229** (558.872229 USDT).
