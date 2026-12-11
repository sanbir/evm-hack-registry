# Centrifuge — transferAssets cannot pull the TransferProxy balance

> **Vulnerability classes:** vuln/logic/missing-allowance · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu_exp.sol](test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **1,000,000 RWA** sent into TransferProxy stays there; the escrow receives **0** |
| **Protocol** | Centrifuge `PoolManager.transferAssets` / `TransferProxy` |
| **Vulnerable code** | `transferFrom` the proxy with no allowance set for the pool manager |
| **Bug class** | Missing allowance, so bridged assets are frozen in the proxy |
| **Finding** | Spearbit — Centrifuge, July 2024 · id 35790 |
| **Report** | [Centrifuge Spearbit review, July 2024](https://github.com/spearbit/portfolio/blob/master/pdfs/Centrifuge-Spearbit-Security-Review-July-2024.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.md) |
| **Status** | Fixed by setting the poolManager allowance on the proxy. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`transferAssets` moves tokens from the TransferProxy to the escrow with `transferFrom`. The proxy never approves the pool manager. The pull returns false.

**1,000,000 RWA** transferred into the proxy remains there. The escrow balance stays **0**. The same pull on a proxy that approved the manager delivers **1,000,000** to the escrow and leaves the proxy at **0**.

`run()` does not warp.

## The vulnerable code

```solidity
function transferAssets(address asset, uint256 amount) external returns (bool pulled) {
    // @> VULN: the proxy has no allowance for PoolManager, so the pull cannot succeed
    pulled = Asset(asset).transferFrom(address(proxy), address(escrow), amount);
}
```

The audited note is `TransferProxyFactory.sol` L18: `transferAssets` reads the proxy balance through `transferFrom`, and no allowance is set for `poolManager`.

## Root cause

`transferFrom` spends the proxy's allowance for the caller. Deployment of the proxy does not call `approve(poolManager)`. Every later pull fails, and the tokens have no other exit in this path.

## Preconditions

- Assets have been transferred into the TransferProxy. Here that amount is **1,000,000 RWA** (18 decimals).
- `allowance[proxy][poolManager]` is **0**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Transfer **1,000,000 RWA** to the proxy. Its balance is **1,000,000**.
2. `PoolManager.transferAssets` calls `transferFrom(proxy, escrow, 1_000_000 ether)`.
3. The token returns false because the allowance is **0**.
4. The proxy balance is still **1,000,000**. The escrow balance is **0**.

Control: the proxy approves the manager for `type(uint256).max` before the pull. The escrow receives **1,000,000** and the proxy balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["1000000 RWA is sent to TransferProxy"] --> B["PoolManager.transferAssets calls transferFrom"]
  B --> C["Proxy allowance for the manager is 0"]
  C --> D["transferFrom returns false"]
  D --> E["Proxy balance stays 1000000"]
  E --> F["Escrow balance stays 0"]
  F --> G["An approval lets the same pull empty the proxy"]
```

## Impact

**1,000,000 RWA** is frozen in the TransferProxy. Users who sent assets into that proxy cannot have them forwarded, and the escrow that should custody them holds **0**.

## Remediation

In the proxy's deployment, `approve(poolManager, type(uint256).max)` for each asset `transferAssets` pulls, which is the fix the report asked for.

## Fix

**Have the TransferProxy approve the pool manager before the pull.** `transferAssets` first
checks the proxy's allowance for the manager; if it is 0, the proxy approves the manager for
`type(uint256).max`. Then the unchanged `transferFrom(proxy, escrow, amount)` runs. One line
changes; the storage layout and the interface are as before. This is the step Centrifuge shipped in
`TransferProxy.transfer()` ([liquidity-pools commit 7b367a6](https://github.com/centrifuge/liquidity-pools/commit/7b367a604bcf3bf7de5afb1bcfd956f922669779),
"Add fixes from Spearbit review").

```diff
     function transferAssets(address asset, uint256 amount) external virtual returns (bool pulled) {
-        // @> VULN: the proxy has no allowance for PoolManager, so the pull cannot succeed
+        if (Asset(asset).allowance(address(proxy), address(this)) == 0) proxy.approve(asset, address(this), type(uint256).max); // FIX: proxy approves the manager first
         pulled = Asset(asset).transferFrom(address(proxy), address(escrow), amount);
     }
```

**Why it stops the exploit.** The tokens got stuck because `transferFrom` had no allowance to
spend and returned false. With the fix the proxy approves the manager first, so the pull moves
the 1,000,000 RWA: the proxy drops to 0 and the escrow holds 1,000,000. The run's own check that
the pull failed (`require(pulled == false)`) then reverts with `pulled`, and the run is rolled
back. Sending 1,000,000 RWA into the proxy again and calling `transferAssets` forwards all of
it to the escrow.

**Provenance.** Spearbit recommended setting an allowance for the `poolManager` in
TransferProxy. Centrifuge's response cites commit `5e11282a`, which is not in the public
`centrifuge/liquidity-pools` history. The fix is in that repository as commit 7b367a6 (#389):
`TransferProxy.transfer()` calls `safeApprove(token, poolManager, type(uint256).max)` when
`allowance(this, poolManager) == 0`, then calls `poolManager.transferAssets`. The approval is
granted on the first transfer, not when the proxy is deployed, as the Remediation section above
says. In this PoC's model `PoolManager.transferAssets` is the entry point and the proxy exposes
only `approve()`, so the same approve-if-zero step runs at the top of `transferAssets` through
the proxy's `approve()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.sol](patch/src/test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.sol);
[test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu_patch.sol](test/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_leaves_the_assets_in_the_proxy` (control, original code) | PASS: pull returns false, 1,000,000 RWA stuck in the proxy, escrow 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `pulled`; the same 1,000,000 RWA deposit is then forwarded: escrow 1,000,000, proxy 0 |
| `test_patched_repeatedDepositsAreForwarded` (functionality) | PASS: 40 then 110 RWA pulled from two deposits, escrow 150, approval granted once at max; a pull above the proxy's balance reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the line where the proxy approves
the manager before the pull.

## Sources

- [AuditVault finding 35790](https://github.com/Auditware/AuditVault/blob/main/findings/35790-assets-can-get-stuck-in-transferproxy-spearbit-none-centrifu.md)
- [Spearbit Centrifuge review, July 2024](https://github.com/spearbit/portfolio/blob/master/pdfs/Centrifuge-Spearbit-Security-Review-July-2024.pdf)

### Taxonomy

- `severity/high`
- `vuln/logic/missing-allowance`
- `vuln/dos/frozen-funds`
