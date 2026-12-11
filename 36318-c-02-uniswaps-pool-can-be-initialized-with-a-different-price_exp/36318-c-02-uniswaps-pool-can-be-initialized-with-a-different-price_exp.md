# Serious — Uniswap's pool can be initialized with a different price

> **Vulnerability classes:** vuln/oracle/spot-price-manipulation · vuln/dex/front-run-pool-init · vuln/logic/unverified-external-state

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_exp.sol](test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.md -->
<!-- date: 2024-06 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/pashov` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/options` · `sector/token` · genome: `spot-price` · `data-corruption/price-manipulation` · `frontrun` · `frontrun-exposure` · `oracle-manipulation-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an attacker can front-run pool creation to set an arbitrary price, then drain a large, disproportionate amount of WETH from the liquidity the protocol itself deposits |
| **Protocol** | **Serious** market protocol — a bonding-curve-style token launcher that graduates fully-funded tokens into a Uniswap V3 pool |
| **Vulnerable code** | `SeriousMarketProtocol.createPoolAndAddLiquidity(address tokenAddress)` — the "create the pool only if it doesn't already exist" branch |
| **Bug class** | Trusting unverified external state: the price of an already-existing pool is never checked against the protocol's intended target before liquidity is added |
| **Finding** | Pashov Audit Group — Serious-security-review · #36318 (C-02) |
| **Report** | [pashov/audits — Serious-security-review.md](https://github.com/pashov/audits/blob/master/team/md/Serious-security-review.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The client
repo for "Serious" is not publicly linked from the Pashov report; this PoC
is reduced directly from the finding's own quoted
`createPoolAndAddLiquidity` function and coded PoC, matching this project's
Class-C fallback for audits whose client repo cannot be located. Uniswap
V3's tick math / concentrated liquidity is replaced with a minimal mock that
preserves exactly the economics the bug needs: a mint that only deposits
what the CURRENT price allows, and a swap whose payout scales with that same
price, capped by the pool's real reserves.

---

## TL;DR

1. `createPoolAndAddLiquidity` creates AND initializes the Uniswap V3 pool
   **only if it doesn't already exist**.
2. Anyone can create and initialize a Uniswap V3 pool for any token pair, at
   any price, at any time — including BEFORE the protocol's own call.
3. If the pool already exists when the protocol calls this function, the
   protocol skips initialization entirely and just adds its FIXED target
   liquidity amounts (a set WETH amount, a set token amount) — at whatever
   price is already live.
4. At an extreme price, Uniswap's concentrated-liquidity math deposits
   nearly ALL of the target WETH, paired with only a tiny sliver of the sale
   token — the rest of the token amount goes undeployed.
5. An attacker who holds even 1 unit of the sale token (bought cheaply
   beforehand via the bonding curve) can then swap it for a hugely
   disproportionate amount of WETH — up to the pool's now-inflated reserve,
   which the protocol's OWN deposit just created.
6. HARM in the PoC: the finding's own console output shows roughly 1 gwei
   spent buying 1 token, then ~7.03 WETH received back from the skewed pool.
   This reduction reproduces the same mechanism and a comparable ratio: the
   protocol deposits 10 ETH of target liquidity against a sliver of token at
   a 7x-skewed price, and the attacker's 1-token swap drains 7 of those 10
   ETH.

---

## The vulnerable code

Verbatim from the finding (`SeriousMarket.createPoolAndAddLiquidity`, Pashov
Audit Group, Serious-security-review):

```solidity
function createPoolAndAddLiquidity(address tokenAddress) external nonReentrant returns (address) {
    ...
    // Create the pool if it doesn't already exist
@>  address pool = uniswapFactory.getPool(address(weth), tokenAddress, poolFee);
@>  if (pool == address(0)) {
@>      pool = uniswapFactory.createPool(address(weth), tokenAddress, poolFee);
@>      uint160 sqrtPriceX96 = tokenAddress < address(weth) ? sqrtPriceX96WETHToken1 : sqrtPriceX96ERC20Token1;
@>      IUniswapV3Pool(pool).initialize(sqrtPriceX96);
@>  }

    // Mint parameters for providing liquidity
    // ...

    // Add liquidity
    (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1) = positionManager.mint(params);
    ...
}
```

**Fix** (per the finding): create the token AND pool atomically inside this
function (removing the front-run window entirely), or use a wrapper token
with internal accounting until the pool has been safely initialized — and
remove the "if it doesn't exist" check, passing a `create2` salt so the
function is never a silent no-op.

---

## Root cause

The function treats "the pool already exists" as equivalent to "the pool is
at the price we expect." Those are unrelated facts: pool CREATION is
permissionless in Uniswap V3, and the resulting price is whatever the
FIRST caller to initialize it chose. Because there is no check comparing the
live price to any intended value, and no atomicity between token creation and
pool creation, an attacker gets a free window to set the price before the
protocol's liquidity is added at that price.

---

## Preconditions

- The attacker can create and initialize the WETH/sale-token pool before the
  protocol calls `createPoolAndAddLiquidity` (always possible — pool
  creation is permissionless and the protocol has no way to reserve the pool
  address in advance without a `create2` salt).
- The attacker holds at least a small amount of the sale token (bought
  cheaply beforehand via the bonding curve, before the pool exists).

No privileged role, and the cost is negligible (Uniswap pool creation +
initialization + minting a tiny amount of the sale token).

---

## Attack walkthrough

1. Before the protocol ever calls `createPoolAndAddLiquidity`, the attacker
   creates and initializes the WETH/sale-token pool themselves, choosing an
   extreme price.
2. The protocol later calls `createPoolAndAddLiquidity`. It checks whether
   the pool exists — it does — so it skips initialization and proceeds
   straight to adding liquidity, at the attacker's price, with no check.
3. At that skewed price, the protocol's fixed liquidity targets (a set WETH
   amount, a set token amount) resolve to: nearly all of the WETH gets
   deposited, paired with only a tiny fraction of the token amount. The rest
   of the token amount stays undeployed.
4. The attacker swaps their small pre-bought token balance into the pool.
   At the skewed price, this yields a hugely disproportionate amount of WETH
   — capped only by the pool's now-inflated WETH reserve, which the
   protocol's own deposit just created.

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker buys a small amount of the sale token via the bonding curve"] --> B["Attacker creates + initializes the WETH/token pool FIRST, at a skewed price"]
    B --> C["Protocol calls createPoolAndAddLiquidity"]
    C --> D{"Does the pool already exist?"}
    D -- "VULN: yes -- skip initialization, trust the live price" --> E["Add fixed target liquidity AT THE SKEWED PRICE"]
    E --> F["Nearly all target WETH deposited, paired with only a sliver of the token amount"]
    F --> G["Attacker swaps their small token balance -- receives disproportionate WETH, capped by the pool's now-inflated reserve"]
```

```mermaid
sequenceDiagram
    participant Att as Attacker
    participant P as Uniswap V3 pool
    participant M as SeriousMarketProtocol
    Att->>P: createPool(weth, token) + initialize(SKEWED_PRICE)
    Note over P: price fixed at attacker's choice
    M->>P: getPool(weth, token) -- already exists
    Note over M: VULN: skips initialize(), trusts the live price
    M->>P: mint(tokenAmount, ethAmount) -- desired amounts
    P-->>M: only the amounts the skewed price allows are used
    Note over P: reserve now heavily WETH-weighted at the skewed price
    Att->>P: swap(1 token) 
    P-->>Att: disproportionate WETH out, capped by the reserve
```

## Remediation

Per the finding's recommendations, remove the front-run window by making
token/pool creation atomic and dropping the silent "already exists" no-op:

```diff
-   address pool = uniswapFactory.getPool(address(weth), tokenAddress, poolFee);
-   if (pool == address(0)) {
-       pool = uniswapFactory.createPool(address(weth), tokenAddress, poolFee);
-       uint160 sqrtPriceX96 = tokenAddress < address(weth) ? sqrtPriceX96WETHToken1 : sqrtPriceX96ERC20Token1;
-       IUniswapV3Pool(pool).initialize(sqrtPriceX96);
-   }
+   // Create the token itself (or a wrapper) and the pool atomically inside
+   // this same function/transaction, using a `create2` salt so the pool
+   // address cannot be pre-computed and pre-empted, and so this step is
+   // never a silent no-op against an attacker-controlled existing pool.
```

## Fix

**Always initialize the pool in createPoolAndAddLiquidity instead of skipping an existing one.**
`createPoolAndAddLiquidity()` loses its "only if it does not already exist" branch and always
calls `pool.initialize(NORMAL_PRICE)`. The pool accepts only one initialization, so if anyone
initialized it first, the call reverts with `AI` and the market adds no liquidity at a price it did
not set. Nothing else changes: same storage, same interface, same mint amounts.

```diff
     function createPoolAndAddLiquidity() external returns (uint256 tokenUsed, uint256 wethUsed) {
-        // @> VULN: only initializes the pool if it does not already exist. If an
-        // attacker pre-created and initialized the pool at a DIFFERENT price,
-        // this silently accepts and adds liquidity at THAT price instead of the
-        // protocol's intended one -- with no check that the two match.
-        if (!pool.initialized()) {
-            pool.initialize(NORMAL_PRICE);
-        }
+        // FIX (C-02): no "only if it does not already exist" branch. The market
+        // always initializes the pool itself, at its own NORMAL_PRICE. If anyone
+        // initialized the pool first, initialize() reverts ("AI") and the whole
+        // call reverts, so the market's liquidity is never added at a price it
+        // did not set. (The audit pairs this with creating the token inside the
+        // launch via create2 + salt, so nobody can pre-compute its pool first.)
+        pool.initialize(NORMAL_PRICE);
         token.approve(address(pool), tokenAmount);
         weth.approve(address(pool), ethAmount);
         (tokenUsed, wethUsed) = pool.mint(address(this), tokenAmount, ethAmount);
```

**Why it stops the exploit.** The attack needs the market to deposit its 10 WETH while the pool
sits at the attacker's 7x price. With the fix, the market's own `initialize()` runs first and
reverts with `AI` because the attacker already initialized the pool, so `run()` reverts before
any approve or mint. The market keeps its 10 WETH and 1,000,000 tokens, the pool holds no WETH,
and the attacker's 1-token swap never happens: 0 WETH drained instead of 7.

**Provenance.** Pashov's C-02 recommendation: remove the pool-existence check (Uniswap V3's
`initialize` reverts if the pool is already initialized) and create the token inside
`createPoolAndAddLiquidity` with `create2` and a salt, so the call is not a silent no-op and the
token's pool cannot be pre-computed and initialized by someone else. The report lists a
fixes-review commit in `serious-market/serious-core`, but that repository is not public, so the
code Serious shipped could not be checked. The patch applies the first half. The create2 half
has no counterpart in this reduction, where the token is deployed before the launch; without it a
front-runner can still make the launch revert (a denial of service), but can no longer take the
market's WETH.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.sol](patch/src/test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.sol);
[test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_patch.sol](test/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_drains_disproportionate_weth_via_skewed_price` (control, original code) | PASS: 10 WETH added at the 7x price, 1 token swapped for 7 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AI`; market keeps 10 WETH and 1,000,000 tokens, attacker gets 0 WETH |
| `test_patched_honestLaunchAddsLiquidityAtIntendedPrice` (launch still works) | PASS: pool initialized at 1:1, 10 WETH + 10 tokens added, 1 token swaps for 1 WETH |
| `test_patched_secondLaunchReverts` | PASS: a second launch call reverts with `AI` instead of adding liquidity again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the market's `initialize()` call
that now reverts.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price_exp
forge test -vvv
# Fully local -- no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_attacker_drains_disproportionate_weth_via_skewed_price  (the bug)
#   test_control_no_front_run_price_is_normal                    (control: no front-run, normal payout)
```

## Sources

- AuditVault finding: [36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.md](https://github.com/Auditware/AuditVault/blob/main/findings/36318-c-02-uniswaps-pool-can-be-initialized-with-a-different-price.md)
- Pashov report: [Serious-security-review.md](https://github.com/pashov/audits/blob/master/team/md/Serious-security-review.md)
- Client repo: not publicly linked from the report; this PoC is reduced from the finding's own quoted `SeriousMarket.createPoolAndAddLiquidity` source and coded PoC.
