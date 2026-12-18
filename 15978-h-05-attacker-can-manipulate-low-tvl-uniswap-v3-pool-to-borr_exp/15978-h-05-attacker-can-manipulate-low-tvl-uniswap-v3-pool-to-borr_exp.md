# ParaSpace — [H-05] Attacker can manipulate low-TVL Uniswap V3 pool to borrow

> **Vulnerability classes:** oracle manipulation · low-liquidity · direct drain / bad debt

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/dex` · `sector/lending` · `sector/oracle` · genome: `decimal-mismatch` · `trigger/low-liquidity` · `direct-drain` · `oracle-manipulation-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — borrow against inflated low-TVL UniV3 LP; leave protocol with bad debt |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `UniswapV3OracleWrapper.getTokenPrice` — external prices × LP amounts, no TVL whitelist |
| **Bug class** | Manipulable collateral oracle (spot amounts × external prices) |
| **Finding** | Code4rena 2022-11-paraspace · #15978 (H-05) · reporter **minhquanym** |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Any UniV3 position whose tokens are listed can be collateral.
2. Value = token amounts in the position × external oracle prices (no pool TVL check).
3. Attacker owns a thin pool, flash-inflates amounts, borrows max, deflates → keeps loan, leaves ~dust collateral.

---

## The vulnerable code

```solidity
return ((liquidityAmount0 * price0) / (10 ** dec0)) // @> VULN: external spot x amounts, no TVL/whitelist
    + ((liquidityAmount1 * price1) / (10 ** dec1));
```

---

## Diagrams

```mermaid
flowchart LR
    A["Seed low-TVL pool $200"] --> B["Flash-inflate +3e6 token0"]
    B --> C["Oracle values LP ~$3mm"]
    C --> D["Borrow 3e6 DAI"]
    D --> E["Deflate pool back"]
    E --> F["Bad debt: 3e6 debt vs ~$200 coll"]
```

---

## Impact

PoC harm: **3,000,000 DAI** borrowed against an attacker-controlled LP that returns to ~$200 value.

## Remediation

Whitelist UniV3 pools with sufficient TVL; reject thin/attacker-owned pools as collateral.

## Fix

**Value Uniswap V3 positions only from governance-whitelisted pools.** `getTokenPrice()` now
requires the position's pool to be on a whitelist, and only a fixed governance address can add
pools to it. The valuation formula, the storage of the existing variables and the external
interface are unchanged; the patch adds one mapping (after the last state variable), a constant
and the setter.

```diff
     function getTokenPrice(uint256 /*tokenId*/) public view returns (uint256) {
         uint256 liquidityAmount0 = pool.pos0();
         uint256 liquidityAmount1 = pool.pos1();
-        // FIX: whitelist pools with sufficient TVL / use manipulation-resistant sources
-        return ((liquidityAmount0 * price0) / (10 ** dec0)) // @> VULN: external spot x amounts, no TVL/whitelist
+        require(whitelistedPool[address(pool)], "pool not whitelisted"); // FIX: only governance-approved deep pools
+        return ((liquidityAmount0 * price0) / (10 ** dec0)) // external price x amounts: only for whitelisted pools
             + ((liquidityAmount1 * price1) / (10 ** dec1));
     }
+
+    // FIX: pools whose positions may be valued, curated by governance (pools with enough TVL).
+    // The governor is a fixed protocol address, not the deployer of this wrapper.
+    address public constant GOVERNANCE = 0x2222222222222222222222222222222222222222;
+    mapping(address => bool) public whitelistedPool;
+
+    function setPoolWhitelisted(address p, bool ok) external {
+        require(msg.sender == GOVERNANCE, "only governance");
+        whitelistedPool[p] = ok;
+    }
 }
```

**Why it stops the exploit.** The attack prices a position in a pool the attacker created and
fully owns, right after pushing 3,000,000 USDC into it. That pool was never approved by
governance, so `getTokenPrice()` reverts with `pool not whitelisted` on the attacker's first
price read. `run()` reverts as a whole: no DAI is borrowed, the lending pool keeps its 3,000,000
DAI and books no debt. Positions in whitelisted pools are valued exactly as before.

**Provenance.** This is the Recommended Mitigation of the Code4rena finding
([issue #407](https://github.com/code-423n4/2022-11-paraspace-findings/issues/407)): only allow
pools with enough TVL to be collateral, through a whitelist. The issue has no sponsor response
and links no fix, and no ParaSpace fix commit for `UniswapV3OracleWrapper` was found, so the
patch implements the recommendation. Two choices are ours. The whitelist is edited by a fixed
governance address instead of a constructor-set owner, because in this PoC the attacker's
`Exploit` deploys the oracle wrapper and would own it. And it is a curated list rather than an
on-chain spot-TVL threshold: the flash deposit itself lifts the pool's TVL to about $3mm, so a
spot check would pass. The PoC's reduced pool cannot model a deep pool, where moving the
position's amounts means moving the price of the whole pool; the whitelist is what keeps thin
pools out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr.sol](patch/src/test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr.sol);
[test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr_patch.sol](test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 3,000,000 DAI borrowed against the inflated position, which is worth under $300 after the deflate |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `pool not whitelisted`; the lending pool keeps 3,000,000 DAI, the attacker holds 0 DAI, no debt booked |
| `test_patched_onlyGovernanceCanWhitelist` (access) | PASS: the deployer (`Exploit`) and other callers revert with `only governance`; the governance address can whitelist |
| `test_patched_whitelistedPoolStillValuedAndBorrowable` (functionality) | PASS: a whitelisted $1,000,000 pool position is valued at $1,000,000; 600,000 DAI can be borrowed; borrowing past the value reverts with `LTV` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the whitelist check in
`getTokenPrice()`, which reverts on the attacker's first price read.

## Sources

- [AuditVault #15978](https://github.com/Auditware/AuditVault/blob/main/findings/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/UniswapV3OracleWrapper.sol`
