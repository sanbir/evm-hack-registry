# Sablier / PRBProxy — Owner can be temporarily changed within proxy calls

> **Vulnerability classes:** admin-takeover · direct-drain · known-pattern

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/54672-…sol](test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.md -->
<!-- date: 2023-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/streaming` · `sector/staking` · genome: `unbounded-loop` · `direct-drain` · `admin-takeover` · `known-pattern`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — mid-call owner swap steals stream cancel refunds (and any owner-gated action) |
| **Protocol** | Sablier (PRBProxy) — `_safeDelegateCall` |
| **Vulnerable code** | End-of-call `if (owner_ != owner) revert` only |
| **Bug class** | Transient storage ownership / TOCTOU on owner |
| **Finding** | Cantina — Sablier, Jul 2023 · #54672 · reporter **Zach Obront** |
| **Report** | [cantina_sablier_jul2023.pdf](https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.md) |
| **Fix** | Immutable / non-transferable owner, or registry-based ownership checks |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `execute` DELEGATECALLs a target and only checks that `owner` is unchanged **after** return.
2. The target overwrites storage slot 0 (`owner`) mid-call to a colluding contract.
3. That temporary owner re-enters `execute` to cancel streams and sweep refunds.
4. Original owner is restored so the final check passes — theft succeeds silently.

## Diagrams

```mermaid
flowchart TD
  A["Alice: proxy.execute ContractA"] --> B["DELEGATECALL ContractA"]
  B --> C["sstore owner = ContractB"]
  C --> D["ContractB.execute cancel stream"]
  D --> E["Refund to ContractB treasury"]
  E --> F["sstore owner = Alice"]
  F --> G["post-check owner_ == owner passes"]
```

## Impact

Any value controlled by the proxy owner mid-execution (Sablier refunds, approvals, plugin installs) can be redirected to an attacker while the post-call owner check still succeeds.

## Sources

- [AuditVault #54672](https://github.com/Auditware/AuditVault/blob/main/findings/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.md)
- [Cantina Sablier Jul 2023](https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf)
- Sibling #54666 plugin collision already shipped; same PRBProxy surface

## Fix

**Make the proxy owner immutable so a delegatecall cannot change it.** `owner` is an immutable assigned in the constructor. `execute` still accepts only that owner, and its signature is unchanged. `minGasReserve` occupies slot 0. This is the fix prb-proxy shipped in v4 ([PR #119](https://github.com/PaulRBerg/prb-proxy/pull/119), [v4.0.1 `PRBProxy.sol`](https://github.com/PaulRBerg/prb-proxy/blob/v4.0.1/src/PRBProxy.sol)).

```diff
-/// @notice Reduced PRBProxy with the post-delegatecall owner check.
+/// @notice Reduced PRBProxy. Owner is immutable, so a DELEGATECALL cannot change it.
 contract PRBProxy {
-    // storage slot 0 — targeted by the mid-call owner swap
-    address public owner;
+    // immutable: not a storage slot, so sstore during execute cannot change it
+    address public immutable owner;
     uint256 public minGasReserve = 5000;
```

**Why it stops the exploit.** The same call delegatecalls a target that writes slot 0 and calls `execute` again. `onlyOwner` reads the immutable owner, still Alice, so the second `execute` reverts with `not owner`. That revert unwinds the call. The lockup keeps its 1000 STREAM (`1000e18`), the treasury balance stays 0, and the stream is not canceled.

**Provenance.** Cantina recommended making the owner immutable, or checking `PRBProxyRegistry` on `execute` if a proxy had to stay transferable. prb-proxy v4 made `owner` immutable and removed `transferOwnership` (PR #119; the changelog also lists the immutable owner under [#120](https://github.com/PaulRBerg/prb-proxy/pull/120)). This reduction has no registry and no `transferOwnership`, so the patch is the immutable owner. The end-of-call comparison remains; both reads are the immutable, so the comparison cannot fail. v4 drops that comparison when it removes the rest of the proxy's storage. `minGasReserve` stays, and the gas stipend is unchanged. The sponsor status also names Sablier periphery [PR #104](https://github.com/sablier-labs/v2-periphery/pull/104) for targets that should call `owner()` instead of reading a storage slot. This reduction's lockup records the sender when the stream is created and does not read the proxy owner from storage.

**Verified with Foundry.** The patched copy is [patch/src/test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.sol](patch/src/test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.sol). [test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing_patch.sol](test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: treasury receives `1000e18`, and `owner` is Alice again |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not owner`; lockup keeps `1000e18`, treasury stays 0, stream not canceled |
| `test_patched_ownerExecuteStillCancelsOwnStream` (owner `execute` still works) | PASS: a non-owner `execute` reverts with `not owner`; Alice's `execute` cancels the stream and the proxy receives `1000e18`; `owner` stays Alice; slot 0 stays 5000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed proxy. "Go to the fix" stops on the `onlyOwner` check that reverts the re-entered `execute`.
