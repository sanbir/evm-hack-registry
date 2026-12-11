# Sablier Bob Escrow — Circular slippage protection in `SablierLidoAdapter::_wstETHToWeth` enables sandwich attacks

> **Vulnerability classes:** vuln/oracle/spot-price · impact/mev/sandwich · misassumption/price-cannot-be-manipulated

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC. Full trace:
> [output.txt](output.txt). PoC:
> [test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow_exp.sol](test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.md -->
<!-- date: 2026-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — sandwich attacker steals a portion of every adapter vault's WETH at unstake; loss is permanent for all subsequent redemptions |
| **Protocol** | [Sablier](https://sablier.com) Bob Escrow (Lido adapter) |
| **Vulnerable contract** | `SablierLidoAdapter::_wstETHToWeth` |
| **Bug class** | On-chain slippage derived from manipulable DEX spot price (circular check) |
| **Finding** | Cyfrin — Sablier Bob Escrow v2.0, 2026-03-25 · #65583 |
| **Report** | [solodit Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-25-cyfrin-sablier-bob-escrow-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.md) |
| **Status** | Audit finding — fixed by replacing Curve `get_dy` with Chainlink oracle ([2e0abaf](https://github.com/sablier-labs/lockup/commit/2e0abaf7b026126895443b416bd4bf3e7d6c9bea)). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC
models Curve reserve manipulation and shows the circular slippage check
passing while the vault permanently receives a depressed WETH amount.

---

## TL;DR

1. `_wstETHToWeth` sets `minEthOut` from Curve `get_dy` (current reserves).
2. `exchange` reads the **same** reserves — so a sandwich that depresses the
   pool makes both quote and swap use the manipulated price.
3. Slippage tolerance only guards movement *between* `get_dy` and `exchange`
   in the same tx (always zero) — the protection is **circular**.
4. `unstakeTokensViaAdapter` is **permissionless** — attacker chooses timing.
5. Depressed rate is written once to `_wethReceivedAfterUnstaking` → every
   user redeem forever pays less.

---

## The vulnerable code

```solidity
function _wstETHToWeth(uint128 wstETHAmount) private returns (uint128 wethReceived) {
    uint256 stETHAmount = WSTETH.unwrap(wstETHAmount);

    // @> VULN: minEthOut derived from get_dy (manipulable current reserves)
    uint256 expectedEthOut = CURVE_POOL.get_dy(1, 0, stETHAmount);
    uint256 minEthOut = (expectedEthOut * (UNIT - slippageTolerance)) / UNIT;
    uint256 ethReceived = CURVE_POOL.exchange(1, 0, stETHAmount, minEthOut);

    if (ethReceived < minEthOut) revert("slippage exceeded");
    return uint128(ethReceived);
}
```

### Recommended fix

Use a Chainlink stETH/ETH oracle (or caller-supplied `minEthOut`) instead of
the Curve spot quote:

```solidity
uint256 oraclePrice = _getStETHToETHOraclePrice();
uint256 fairEthOut = stETHAmount * oraclePrice / 1e18;
uint256 minEthOut = ud(fairEthOut).mul(UNIT.sub(slippageTolerance)).unwrap();
```

---

## Root cause

On-chain slippage floors computed from the same AMM spot the swap executes
against cannot detect a pre-transaction sandwich. The check only proves
`exchange` did not move *further* after `get_dy` in the same atomic call —
which is always true.

---

## Preconditions

- Adapter vault with staked wstETH ready to unstake.
- Attacker can manipulate Curve stETH/ETH reserves (flashloan) and call
  `unstakeTokensViaAdapter` (permissionless once settled).

---

## Attack walkthrough

1. **Front-run:** dump stETH into Curve → stETH/ETH rate −4%.
2. **Call** `unstakeTokensViaAdapter`:
   - `get_dy` → 96 (depressed)
   - `minEthOut` → 96 × 0.995 = 95.52
   - `exchange` → 96, **passes**
3. **Back-run:** restore pool; keep sandwich profit (4 WETH in the PoC).
4. `_wethReceivedAfterUnstaking` = 96 forever → all redemptions short ~4%.

---

## Diagrams

```mermaid
sequenceDiagram
  participant Att as Attacker
  participant Curve as Curve stETH/ETH
  participant Bob as SablierBob
  participant Ad as SablierLidoAdapter

  Att->>Curve: front-run dump stETH #59; rate -4pct
  Att->>Bob: unstakeTokensViaAdapter
  Bob->>Ad: unstakeFullAmount / _wstETHToWeth
  Ad->>Curve: get_dy #59; returns depressed 96
  Note over Ad: minEthOut = 96 * 0.995 = 95.52
  Ad->>Curve: exchange #59; pays 96 #59; check passes
  Note over Ad: wethReceivedAfterUnstaking = 96 permanent
  Att->>Curve: back-run #59; sandwich profit 4 WETH
```

```mermaid
flowchart TD
  fr["Front-run manipulate reserves"] --> gd["get_dy reads depressed spot"]
  gd --> min["minEthOut = depressed * tolerance"]
  min --> ex["exchange at depressed rate"]
  ex --> pass{"ethReceived >= minEthOut?"}
  pass -->|"yes always under sandwich"| store["store depressed wethReceived"]
  store --> harm["All user redeems permanently reduced"]
```

---

## Impact

- Attacker steals the gap between fair and manipulated stETH/ETH rate on every
  adapter-vault unstake they sandwich.
- Loss capped per vault by max slippage tolerance (~5%), but **cumulative**
  across all vaults the attacker monitors.
- PoC: 100 WETH vault → 96 to users, **4 WETH** sandwich profit; ≥3% permanent loss.

---

## Taxonomy (AuditVault)

- `severity/high`
- `sector/dex` · `sector/liquid-staking` · `sector/streaming` · `sector/oracle`
- `platform/cyfrin`
- genome: `spot-price` · `sandwich` · `defi/sandwich-attack` · `known-pattern`
- `misassumption/oracle-is-reliable` · `misassumption/price-cannot-be-manipulated`
- `fix/use-twap`

---

## Fix

**Take the slippage floor from a Chainlink stETH/ETH oracle instead of Curve's get_dy.** This is
the fix Sablier shipped ([2e0abaf](https://github.com/sablier-labs/lockup/commit/2e0abaf7b026126895443b416bd4bf3e7d6c9bea),
plus the zero-price check from [7fae842](https://github.com/sablier-labs/lockup/commit/7fae8429bdb2b88d4b0e63dcf25eb8a1477e5a8a)):
`_wstETHToWeth` prices the unstaked stETH with the oracle, applies the 0.5% tolerance to that fair
output, and reverts if the oracle price is zero. The swap itself, the post-swap check and
`unstakeFullAmount` are unchanged.

```diff
-        // Get expected amount of ETH to receive from swapping stETH for ETH via Curve.
-        // @> VULN: minEthOut is derived from get_dy, which reads the same
-        //    current (attacker-manipulable) reserves that exchange reads.
-        //    Slippage only guards price movement BETWEEN get_dy and exchange
-        //    in the same tx (always zero). Sandwich front-run depresses both.
-        //    FIX: use Chainlink stETH/ETH oracle (or caller-supplied minOut).
-        uint256 expectedEthOut = CURVE_POOL.get_dy(1, 0, stETHAmount);
+        // Get the stETH/ETH price from the Chainlink oracle in its native 18 decimals.
+        // FIX: the reference price no longer comes from get_dy on the Curve pool the swap
+        //    trades against, so a front-run that skews the pool's reserves cannot pull
+        //    minEthOut down with the swap.
+        uint128 oraclePrice = _safeOraclePrice(stETHETHOracle);
 
+        // Check: the oracle price is not zero.
+        if (oraclePrice == 0) {
+            revert("oracle price zero");
+        }
+
+        // Calculate the fair ETH output using the oracle price as a manipulation-resistant reference.
+        uint256 fairEthOut = (stETHAmount * oraclePrice) / 1e18;
+
         // Calculate minimum acceptable output with slippage tolerance.
-        // ud(expectedEthOut).mul(UNIT.sub(slippageTolerance)).unwrap() → plain math
-        uint256 minEthOut = (expectedEthOut * (UNIT - slippageTolerance)) / UNIT;
+        // ud(fairEthOut).mul(UNIT.sub(slippageTolerance)).unwrap() → plain math
+        uint256 minEthOut = (fairEthOut * (UNIT - slippageTolerance)) / UNIT;
```

The rest of the diff is wiring: a `stETHETHOracle` address appended after `sablierBob` with a
one-time `setStETHETHOracle`, a `_safeOraclePrice` helper (Sablier's `SafeOracle.safeOraclePrice`
with `normalize: false`: 0 for an unset oracle, a failed call, 0 or more than 36 decimals, a
non-positive or oversized price, or an `updatedAt` in the future), a fixed-answer
`MockStETHETHFeed`, and one line in the `Exploit` constructor that deploys the feed at
1 stETH = 1 ETH and sets it.

**Why it stops the exploit.** The sandwich works because the front-run lowers the quote and the
swap together. After the fix the front-run still makes the pool pay 96 WETH for 100 stETH, but the
floor is 0.995 × 100 stETH × 1.0 = 99.5 WETH from the oracle (95.52 in the vulnerable run). The
pool's `min_dy` check (`require(actualOutput >= minDy, "slippage")`) rejects the swap and the whole
unstake reverts: no WETH amount is recorded for the vault, it keeps its 100 wstETH, the attacker
gets no WETH, and a later unstake at the fair price pays the full 100 WETH.

**Provenance.** Cyfrin recommended a Chainlink stETH/ETH oracle or a caller-supplied `minEthOut`;
Sablier shipped the oracle, adding an immutable `STETH_ETH_ORACLE` constructor argument, and after
the mitigation review added the zero-price revert. Cyfrin marked it Verified, noting that there is
no staleness check, a design choice so users can still exit when the oracle lags. The patch keeps
that choice. This PoC's reduced adapter already sets `sablierBob` through a one-time setter
instead of the constructor, so the feed is set the same way; the `Exploit` deploys the feed after
`SablierBob`, so the six contracts of the original run keep their addresses, and `run()` is
unchanged. The adapter keeps the PoC's plain-math stand-in for `UD60x18` and its revert strings.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.sol](patch/src/test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.sol);
[test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow_patch.sol](test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_run_sandwichOnUnstaking` (control, original code) | PASS: vault records 96 WETH instead of 100, attacker keeps 4 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `slippage`; nothing recorded, vault keeps 100 wstETH, attacker 0 WETH; a later fair unstake pays 100 WETH |
| `test_patched_unstakeAtFairPricePaysFull` (functionality) | PASS: unskewed pool, unstake pays 100 WETH |
| `test_patched_smallPoolMoveWithinToleranceStillUnstakes` (functionality) | PASS: a 0.3% pool move stays within the 0.5% tolerance, unstake pays 99.7 WETH |
| `test_patched_zeroOraclePriceReverts` (the 7fae842 check) | PASS: a zero oracle price reverts with `oracle price zero` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed adapter. "Go to the fix" stops on `minEthOut`, now 99.5 WETH from
the oracle instead of 95.52 from the skewed pool.

---

## Sources

- [AuditVault finding #65583](https://github.com/Auditware/AuditVault/blob/main/findings/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.md)
- [Cyfrin report — Sablier Bob Escrow v2.0 (2026-03-25)](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-25-cyfrin-sablier-bob-escrow-v2.0.md)
- Vulnerable source: [sablier-labs/lockup@3c669df](https://github.com/sablier-labs/lockup/tree/3c669df3ffd53828fe3b6ec6284316f76bdabb70) — `bob/src/SablierLidoAdapter.sol` `_wstETHToWeth` (parent of oracle fix `2e0abaf`)
- Fix: [2e0abaf — Chainlink oracle for minEthOut](https://github.com/sablier-labs/lockup/commit/2e0abaf7b026126895443b416bd4bf3e7d6c9bea) · [7fae842 — revert on zero oracle price](https://github.com/sablier-labs/lockup/commit/7fae8429bdb2b88d4b0e63dcf25eb8a1477e5a8a)
- Pattern reference: [On-chain slippage calculation can be manipulated](https://dacian.me/defi-slippage-attacks#heading-on-chain-slippage-calculation-can-be-manipulated)
