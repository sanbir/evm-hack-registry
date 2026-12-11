# Alchemix: the swap fills at 1980, below the 2475 alUSD floor

> **Vulnerability classes:** vuln/defi/slippage · vuln/oracle/wrong-feed

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.md -->
<!-- date: 2024-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Alchemix |
| **Finding** | Sherlock 2024-04-alchemix H-1, AuditVault 32243 |
| **Vulnerable code** | `OptimismRewardCollector.getExpectedExchange` |
| **Harm** | 1000 OP is swapped with a floor of 1980 alUSD. The real 1% floor is 2475. The fill is 1980, and 495 is kept by the searcher |
| **Chain** | local synthetic |

## TL;DR

The collector prices the OP rewards in USD and treats that number as alUSD. 1000 OP at $2 becomes an expected 2000. alUSD is $0.80, so the fair alUSD out is 2500. With 100 bps of slippage the buggy floor is 1980 and the real floor is 2475. The router fills the floor it is given. 1980 is worse than 2475. The 495 gap is transferred to the caller. The control uses the alUSD price, rejects 1980, and fills 2475.

## The vulnerable code

```solidity
if (debtToken == alUsd) {
    // @> VULN: OP/USD treats alUSD as $1
    expectedExchange = totalToSwap * uint256(opToUsd) / 1e8;
}
minimum = expectedExchange * SLIPPAGE_BPS / BPS;
```

`opToUsd` is 2e8. `totalToSwap` is 1000. `SLIPPAGE_BPS` is 9900 and `BPS` is 10000. `alUsdToUsd` is 0.8e8. The fair line is `totalToSwap * opToUsd / alUsdToUsd`.

| | alUSD |
|---|---|
| Buggy expected | 2000 |
| Buggy minimum | 1980 |
| Fair expected | 2500 |
| Fair minimum | 2475 |
| Fill | 1980 |
| Gap | 495 |

## Root cause

The route sells OP for alUSD, but the minimum is computed from the USD value of OP. alUSD is not USD, so the floor sits below the market.

## Preconditions

debtToken is the alUSD address, so the alUSD branch runs. OP is $2 and alUSD is $0.80. Slippage is 1%. The router will fill at the minimum it is passed. One transaction, no timestamp change.

## Attack walkthrough

1. The router is funded with the fair 2500 alUSD. See [output.txt](output.txt).
2. `minimumOut` stores expected 2000 and minimum 1980.
3. `fairOut` stores 2475.
4. The swap fills 1980 to the collector.
5. 495, the amount under the real floor, is paid to the caller.
6. The control calls `swapProtected` with minOut 1980 and floor 2475. That reverts. The same call with minOut 2475 fills 2475.

## Diagrams

```mermaid
flowchart TD
    A["1000 OP at 2 dollars"] --> B["Expected exchange uses OP per USD"]
    B --> C["Expected is 2000 alUSD"]
    C --> D["1 percent floor is 1980"]
    D --> E["Fair alUSD out is 2500"]
    E --> F["Real floor is 2475"]
    F --> G["Fill of 1980 leaves 495 with the searcher"]
```

## Impact

The reward swap accepts 1980 alUSD. The protocol's own 1% slippage on the alUSD price would require 2475. 495 alUSD is worse than that minimum. The control will not fill 1980.

## Remediation

Divide by the alUSD/USD price: `expectedExchange = totalToSwap * opToUsd / alUsdToUsd`, then apply `SLIPPAGE_BPS`.

## Fix

**Price the OP rewards in alUSD, not in USD, before applying slippage.** In `getExpectedExchange`
the alUSD branch divides by the alUSD/USD price (`alUsdToUsd`) instead of `1e8`. That is the only
change: the storage layout, the interface and the slippage step in `minimumOut` are as before.
This is the fix Alchemix shipped
([v2-foundry commit f0e7530](https://github.com/alchemix-finance/v2-foundry/commit/f0e7530cde2c006fd13c7c34b695113679a9655b)),
adapted to the PoC's price inputs.

```diff
     function getExpectedExchange(address debtToken) external returns (uint256) {
         if (debtToken == alUsd) {
-            // @> VULN: OP/USD treats alUSD as $1
-            expectedExchange = totalToSwap * uint256(opToUsd) / 1e8;
+            // FIX: price OP in alUSD (OP/USD over alUSD/USD), not in USD
+            expectedExchange = totalToSwap * uint256(opToUsd) / uint256(alUsdToUsd);
         }
         return expectedExchange;
     }
```

**Why it stops the exploit.** The harm is the floor: 1000 OP at $2 was quoted as 2000 alUSD, so the
1% floor was 1980 and the router filled 1980, 495 under the real 2475 floor. With the fix the quote
is 1000 * 2e8 / 0.8e8 = 2500 alUSD and the floor is 2475, the same value `fairOut` computes. The
swap fills 2475 to the collector and the shortfall is 0. The run's check that the quote is the
buggy 2000 (`require(... == 2_000 ether, "expected")`) reverts with `expected` and the whole run is
rolled back: the searcher holds 0 alUSD. Replaying the same steps without the run's checks, the
collector receives 2475 alUSD and nothing is left for the searcher.

**Provenance.** The Sherlock finding recommends calculating with the correct prices. Alchemix's fix
(commit f0e7530) replaced the Chainlink OP/USD quote with a direct OP-to-alUSD rate from the
Velodrome price oracle (OP -> USDC -> alUSD). The PoC's collector has no Velodrome oracle, only the
OP/USD and alUSD/USD prices it already stores, so the patch computes the same OP-to-alUSD rate as
`opToUsd / alUsdToUsd`. The commit's other changes (the alETH branch, a harvester-only
`distributeRewards`, timestamp-based reward timing) are outside this PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.sol](patch/src/test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.sol);
[test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot_patch.sol](test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_fill_1980_is_below_the_2475_floor` (control, original code) | PASS: expected 2000, quoted min 1980, fair min 2475, filled 1980, shortfall 495 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `expected`; searcher holds 0 alUSD; replayed steps quote 2500, floor 2475, fill 2475, shortfall 0 |
| `test_patched_minimumTracksAlUsdPrice` (functionality) | PASS: floor 2475 at $0.80, 1980 at the $1 peg, 3960 at $0.50; non-alUSD branch unchanged; honest swap fills 2475 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed collector. "Go to the fix" stops on the quote that is now priced in alUSD.

## How to reproduce

```bash
cd 32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.md
- Sherlock issue: https://github.com/sherlock-audit/2024-04-alchemix-judging/issues/5
- Collector: https://github.com/sherlock-audit/2024-04-alchemix/blob/main/v2-foundry/src/utils/collectors/OptimismRewardCollector.sol#L120-L126
- Repo: sherlock-audit/2024-04-alchemix
- Synthetic: [test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.sol](test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.sol)
