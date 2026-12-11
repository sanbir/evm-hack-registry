# Vultisig — adversary can prevent the launch of any ILO pool with enough raised capital, at any moment, by providing single-sided liquidity

> **Vulnerability classes:** vuln/oracle/spot-price-manipulation · vuln/dos/permanent-launch-block · vuln/uniswap-v3/single-sided-liquidity-lock

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_exp.sol](test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.md -->
<!-- date: 2024-06 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · `sector/stable` · genome: `spot-price` · `data-corruption/price-manipulation` · `locked-funds` · `dos-resistance` · `oracle-manipulation-resistance` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any address can permanently prevent an ILO pool from launching, at any moment, for the cost of ~1 wei — even after the ILO fully raised its target capital |
| **Protocol** | [Vultisig](https://code4rena.com/reports/2024-06-vultisig) — `ILOManager.sol`, the launch coordinator for Vultisig's Initial Liquidity Offering (ILO) pools |
| **Vulnerable code** | `ILOManager.launch(address uniV3PoolAddress)` — the `require(_cachedProject[uniV3PoolAddress].initialPoolPriceX96 == sqrtPriceX96, "UV3P")` check |
| **Bug class** | Spot-price manipulation of a liquidity-less pool, compounded by an unmitigable single-sided-liquidity lock |
| **Finding** | Code4rena — Vultisig, 2024-06 · #35755 (H-03) · reporter **nnez** |
| **Report** | [2024-06-vultisig](https://code4rena.com/reports/2024-06-vultisig) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC
keeps `launch()`'s price-equality gate **verbatim** (the blamed `@>` line)
from `code-423n4/2024-06-vultisig` commit `befb1b1`, `src/ILOManager.sol`.
The real Uniswap V3 pool (tick math, concentrated liquidity accounting) is
replaced by a minimal mock preserving exactly the two behaviors the bug
needs: a liquidity-less pool's price is freely swappable at zero cost, and
minting single-sided liquidity in the right range blocks any swap attempting
to move it back.

---

## TL;DR

1. `ILOManager.launch()` requires the ILO pool's CURRENT Uniswap V3 price to
   exactly equal the price cached when the project was initialized —
   otherwise it reverts with `"UV3P"`.
2. Before the ILO's own liquidity is added, the pool has NO liquidity, so
   ANY address can swap its price to anything, at zero cost.
3. Normally this would be trivially self-mitigated: swap the price back
   before calling `launch()`. But an attacker can also mint SINGLE-SIDED
   liquidity — supplying only the token on one side of the manipulated price
   — in a tick range straddling the manipulated price and the cached target
   price.
4. That liquidity makes swapping the price back require paying in the
   OTHER token (the sale token), which should not be circulating before
   launch. The mitigation itself becomes impossible.
5. `launch()` now reverts with `"UV3P"` forever, no matter how much capital
   the ILO raised, and no matter when the attack is repeated (the report
   notes it is especially damaging right at the end of a sale, after
   thousands of users have already paid gas to participate).
6. HARM in the PoC: manipulation + mitigation works fine before the attack
   (control), but after minting single-sided liquidity, the same mitigation
   swap reverts, and `launch()` permanently reverts with `"UV3P"`.

---

## The vulnerable code

Verbatim from the finding (`ILOManager.launch`,
`code-423n4/2024-06-vultisig` commit `befb1b1`, `src/ILOManager.sol` L187-L190):

```solidity
function launch(address uniV3PoolAddress) external override {
    require(block.timestamp > _cachedProject[uniV3PoolAddress].launchTime, "LT");
    (uint160 sqrtPriceX96, , , , , , ) = IUniswapV3Pool(uniV3PoolAddress).slot0();
@>  require(_cachedProject[uniV3PoolAddress].initialPoolPriceX96 == sqrtPriceX96, "UV3P");
    address[] memory initializedPools = _initializedILOPools[uniV3PoolAddress];
    require(initializedPools.length > 0, "NP");
    for (uint256 i = 0; i < initializedPools.length; i++) {
        IILOPool(initializedPools[i]).launch();
    }
    emit ProjectLaunch(uniV3PoolAddress);
}
```

**Fix** (per the finding): reserve some ILO liquidity for swapping back
before checking the price, or use a wrapper token around the sale token so
the price-equality dependency can be removed entirely.

---

## Root cause

An exact spot-price equality check is only safe if the price cannot be
manipulated by an outside party between project init and launch. Here it
provably can be — cheaply, at any time, by anyone — because the pool
legitimately has zero liquidity until the ILO's own launch flow adds it.
Worse, Uniswap V3's own single-sided-liquidity feature (perfectly normal
elsewhere) becomes a griefing primitive here: an attacker can lock the price
manipulation in place by making the "obvious" swap-back require a token
that, by design, is not supposed to exist outside the ILO contract before
launch.

---

## Preconditions

- An ILO project has been created and its target price cached (true for
  every ILO pool before launch).
- The Uniswap V3 pool has no liquidity yet from the ILO's own side (true
  before `launch()` succeeds — that's precisely when the pool gets its real
  liquidity).

No privileged role, no specific timing window (the attack can be repeated at
will), and negligible cost.

---

## Attack walkthrough

1. Before any attack, price manipulation on this fresh pool is trivially
   reversible: a swap moves the price down, and a second swap moves it back
   — `launch()` would succeed.
2. The ILO fully raises its target capital and is ready to launch.
3. The attacker swaps the pool's price away from the cached initial price —
   free, since the pool still has no liquidity.
4. The attacker mints single-sided liquidity (supplying only the raise
   token) in a tick range between the manipulated price and the cached
   target price — an ordinary, permissionless Uniswap V3 action, costing as
   little as 1 wei.
5. Anyone attempting the "obvious" mitigation (swap back to the cached
   price) now needs to supply the sale token to cross that liquidity — which
   is not circulating outside the ILO contract before launch. The mitigation
   swap reverts.
6. `launch()` is called: the pool's current price still does not match the
   cached initial price, so it reverts with `"UV3P"` — permanently. The
   ILO's raised capital is stuck; participants must fall back to
   `claimRefund()`.

---

## Diagrams

```mermaid
flowchart TD
    A["ILO pool has no liquidity yet (pre-launch)"] --> B["Attacker swaps price for free -- zero-liquidity pool"]
    B --> C["Attacker mints SINGLE-SIDED liquidity between manipulated price and cached target price"]
    C --> D{"Anyone tries to swap the price back (the obvious mitigation)"}
    D -- "would require the sale token, not yet circulating" --> E["VULN: mitigation swap reverts #40;IIA#41;"]
    E --> F["launch() require#40;cachedPrice == currentPrice#41; -- ALWAYS false now"]
    F --> G["ILO permanently un-launchable -- raised capital stuck, refund-only"]
```

```mermaid
sequenceDiagram
    participant Att as Attacker
    participant P as Uniswap V3 pool (pre-launch, zero liquidity)
    participant M as ILOManager
    Note over P: price == cached initial price -- launch would succeed
    Att->>P: swap(price -> manipulated) -- free, no liquidity yet
    Att->>P: mint(single-sided liquidity, target range)
    Note over P: price permanently stuck at manipulated value
    Note over P: any swap-back now needs the sale token -- unavailable
    Att->>M: (anyone) launch(pool)
    M->>P: slot0() -- reads current price
    M-->>Att: revert("UV3P") -- forever
```

## Remediation

Per the finding's recommendations, either reserve ILO liquidity to swap
back to the target price before the check, or remove the price-equality
dependency entirely with a wrapper token:

```diff
    function launch(address uniV3PoolAddress) external override {
        require(block.timestamp > _cachedProject[uniV3PoolAddress].launchTime, "LT");
+       // Option A: swap a small reserved amount back toward the cached price first,
+       //           sized to make the attack prohibitively expensive to reverse.
+       // Option B: use a wrapper sale token minted/redeemed only at launch,
+       //           removing the dependency on live spot-price equality.
        (uint160 sqrtPriceX96, , , , , , ) = IUniswapV3Pool(uniV3PoolAddress).slot0();
        require(_cachedProject[uniV3PoolAddress].initialPoolPriceX96 == sqrtPriceX96, "UV3P");
        ...
    }
```

## Fix

**Create the launch pool inside launch() at the cached price.** `launch()` no longer reads
`slot0()` of a pool that existed before launch and compares it with the cached price. It creates
the launch pool itself, initialized at the cached price, in the launch transaction. This is the
approach Krystal, which built the Vultisig ILO contracts, shipped after the audit
([KrystalDeFi/ilo-contracts PR #35](https://github.com/KrystalDeFi/ilo-contracts/pull/35)). In the
PoC's reduced manager the change is one appended `launchedPool` mapping and a new `launch()` body.
The other state variables, `initProject()` and the `launch(address)` signature are unchanged.

```diff
 contract ILOManager {
     mapping(address => uint160) public cachedInitialPoolPriceX96;
     mapping(address => uint256) public launchTime;
+    mapping(address => address) public launchedPool; // FIX: the pool launch() creates (appended state)
 ...
     function launch(address uniV3PoolAddress) external {
         require(block.timestamp > launchTime[uniV3PoolAddress], "LT");
-        (uint160 sqrtPriceX96,,,,,,) = MockUniV3Pool(uniV3PoolAddress).slot0();
-        // @> VULN: requires the pool's CURRENT price to exactly equal the price
-        // cached at project-init time. Anyone can move the current price for
-        // free (empty pool) and permanently block it from being moved back
-        // (single-sided liquidity) -- launch can never succeed again.
-        require(cachedInitialPoolPriceX96[uniV3PoolAddress] == sqrtPriceX96, "UV3P");
+        // FIX: create the launch pool here, initialized at the cached price, in the
+        // launch transaction itself (the real fix: createPool + initialize, for a
+        // sale token that is only named at launch). No outside swap or
+        // single-sided mint can have moved its price before this line.
+        launchedPool[uniV3PoolAddress] = address(new MockUniV3Pool(cachedInitialPoolPriceX96[uniV3PoolAddress]));
     }
```

**Why it stops the exploit.** The attack works by moving the price of the empty pre-launch pool
and locking it there with single-sided liquidity, so the equality check in `launch()` can never
pass. In the patched run the attacker still does both, and the swap back still reverts with `IIA`.
But `launch()` no longer looks at that pool: it opens the launch pool at the cached price
(2^96, price 1), so nothing outside the launch transaction could have traded in it. The launch
succeeds, the PoC's own `require(launchPermanentlyBlocked, ...)` reverts with
`harm not demonstrated: launch unexpectedly succeeded`, and the ILO is not blocked.

**Provenance.** The finding recommended reserving sale tokens in the ILO pool to swap the price
back before adding liquidity, or a wrapper around the sale token. Krystal instead redesigned the
launch in PR #35 (commit `c52c7d2`, merged 2024-07-29, after the sponsor confirmed this finding;
the commit message does not cite H-03). Projects are keyed by an id, the sale token is passed in
only at launch, and `launch()` creates and initializes the Uniswap V3 pool at the cached price
(`_initUniV3PoolIfNecessary`) before the ILO pools add their liquidity. The patch models this in
the PoC's reduced manager: the address passed to `initProject()`/`launch()` is now only the
project's key, and the mock pool `launch()` deploys stands in for `createPool` + `initialize`.
Two parts of the real change are not modelled. First, `launch()` becomes `onlyProjectAdmin`: the
`Exploit` deploys the manager itself, so it would be the admin. Second, the real code still
reverts with `UV3P` if a pool for that token pair already exists at another price: the mock has
no pool factory, and the protection relies on that pool not existing before launch. The
Remediation section above lists the finding's two options; neither is what the protocol shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.sol](patch/src/test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.sol);
[test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_patch.sol](test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_launch_permanently_blocked_by_single_sided_liquidity` (control, original code) | PASS: swap-back reverts after the single-sided mint, `launch()` reverts with `UV3P` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: launch unexpectedly succeeded`; with the pre-launch pool still at `MIN_SQRT_RATIO + 1` and locked, `launch()` succeeds and its pool opens at 2^96 with no attacker liquidity |
| `test_patched_launchCreatesPoolAtCachedPrice` (functionality) | PASS: launching before `launchTime` reverts with `LT`; after it, the launch pool opens at the cached price (2 * 2^96) and can be traded |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the line in `launch()` that
creates the launch pool at the cached price, where the vulnerable run reverted with `UV3P`.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_exp
forge test -vvv
# Fully local -- no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_launch_permanently_blocked_by_single_sided_liquidity  (the bug)
#   test_control_no_attack_launch_succeeds                     (control: no attack, launch works)
```

## Sources

- AuditVault finding: [35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.md](https://github.com/Auditware/AuditVault/blob/main/findings/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.md)
- Code4rena report: [2024-06-vultisig](https://code4rena.com/reports/2024-06-vultisig)
- Contest repo: [code-423n4/2024-06-vultisig](https://github.com/code-423n4/2024-06-vultisig) @ `befb1b1` — `src/ILOManager.sol` (`launch()`)
