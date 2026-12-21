# Sablier / PRBProxy — Plugins can be maliciously overridden by colliding signatures

> **Vulnerability classes:** vuln/wrong-condition · admin-takeover · selector-collision

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/54666-…_exp.sol](test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.md -->
<!-- date: 2023-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/streaming` · genome: `wrong-condition` · `admin-takeover`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a colliding plugin silently replaces `onStreamCanceled` and steals stream refunds from the proxy owner |
| **Protocol** | Sablier (PRBProxy integration) — `PRBProxyAnnex.installPlugin` |
| **Vulnerable code** | `plugins[methodList[i]] = plugin` with no collision check |
| **Bug class** | 4-byte selector collision / missing install guard |
| **Finding** | Cantina — Sablier, July 2023 · #54666 · reporter **Zach Obront** |
| **Report** | [cantina_sablier_jul2023.pdf](https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.md) |
| **Fix** | Sablier PR 121 — revert on selector collision |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Plugins are installed by mapping each selector from `methodList()` → plugin address.
2. There is **no check** that the selector is free; a later install overwrites the earlier plugin.
3. A malicious "fee" plugin lists the same selector as Sablier's `onStreamCanceled`.
4. On stream cancel, the proxy DELEGATECALLs the malicious plugin, which sends the refund to the attacker instead of the owner.

## Diagrams

```mermaid
flowchart TD
  A["installPlugin good SablierPlugin"] --> B["plugins onStreamCanceled = good"]
  C["installPlugin malicious plugin"] --> D["plugins onStreamCanceled = bad"]
  B --> C
  D --> E["stream.cancel refunds proxy"]
  E --> F["proxy fallback DELEGATECALL bad plugin"]
  F --> G["refund sent to attacker treasury"]
```

## Impact

Theft of cancel refunds (and potentially all refundable stream value once the attacker gains control flow mid-hook).

## Sources

- [AuditVault #54666](https://github.com/Auditware/AuditVault/blob/main/findings/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.md)
- [Cantina Sablier Jul 2023](https://cdn.cantina.xyz/reports/cantina_sablier_jul2023.pdf)
- Reduced PRBProxyAnnex.installPlugin from the finding (Sablier PR 121 fixed)

## Fix

**Revert installPlugin when the selector is already bound.** `installPlugin` now reverts with `PRBProxyRegistry_PluginMethodCollision` when `methodList()` names a selector that already has a plugin. A free selector is still stored with the same write. No storage variable was added or reordered, and the function signature is unchanged. This is the check PRBProxy shipped in [pull request 121](https://github.com/PaulRBerg/prb-proxy/pull/121).

```diff
-    /// @dev Install a plugin — VERBATIM reduction of PRBProxyAnnex.installPlugin
-    ///      (PRBProxyAnnex.sol#L44-L64). No collision check.
+    /// @dev Install a plugin — reduction of PRBProxyAnnex.installPlugin
+    ///      (PRBProxyAnnex.sol#L44-L64) with the PR #121 collision check.
+    error PRBProxyRegistry_PluginMethodCollision(address currentPlugin, address newPlugin, bytes4 method);
+
     function installPlugin(IPRBProxyPlugin plugin) external {
         require(msg.sender == owner, "not owner");
         bytes4[] memory methodList = plugin.methodList();
         uint256 length = methodList.length;
         if (length == 0) {
             revert("PRBProxy_NoPluginMethods");
         }
         for (uint256 i = 0; i < length;) {
-            // FIX: if (plugins[methodList[i]] != address(0)) revert collision;
-            plugins[methodList[i]] = address(plugin); // @> VULN: no collision check — silent plugin override
+            // Check for collisions.
+            bytes4 method = methodList[i];
+            if (plugins[method] != address(0)) {
+                revert PRBProxyRegistry_PluginMethodCollision({
+                    currentPlugin: plugins[method], newPlugin: address(plugin), method: method
+                });
+            }
+            plugins[method] = address(plugin);
             unchecked {
                 i += 1;
             }
         }
     }
```

**Why it stops the exploit.** The second `installPlugin` lists the same `onStreamCanceled` selector that the first install stored. The new check sees `plugins[method]` is already set and reverts before the write. `run()` reverts with `PRBProxyRegistry_PluginMethodCollision`, so the cancel is never called. The attacker treasury's STREAM balance stays 0, and the 1000e18 STREAM minted to the exploit stays there.

**Provenance.** The finding's recommendation is a collision revert (`PRBProxy_SelectorCollision` with the selector only). The sponsor note says the change was applied in PR 121. That pull request is [PaulRBerg/prb-proxy#121](https://github.com/PaulRBerg/prb-proxy/pull/121) (merge `11b3d6d`), which adds this check in `PRBProxyRegistry.installPlugin`. The same registry diff was merged again the next day as [prb-proxy#129](https://github.com/PaulRBerg/prb-proxy/pull/129). The Key info line that calls it a Sablier pull request points at this PRBProxy change; [sablier-labs/v2-periphery#121](https://github.com/sablier-labs/v2-periphery/pull/121) is a documentation pull request and is not the fix. This reduction keeps `installPlugin` on the proxy and stores `plugins` as `mapping(bytes4 => address)`, so the check reads `plugins[method]` instead of `_plugins[owner][method]` and passes `address(plugin)`. The error name and the three arguments match the shipped error. The later reverse mapping used by uninstall is not in this PoC.

**Verified with Foundry.** The patched copy is [patch/src/test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.sol](patch/src/test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature.sol). [test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature_patch.sol](test/54666-plugins-can-be-maliciously-overridden-by-colliding-signature_patch.sol) runs the same `Exploit` against it. The control is the original `test_exploit`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS (gas 4605636): `run()` completes and its requires hold, including the treasury gaining 1000e18 STREAM |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS (gas 4776717): `run()` reverts with `PRBProxyRegistry_PluginMethodCollision`; treasury STREAM 0; exploit STREAM 1000000000000000000000 |
| `test_patched_cancelRefundsOwner` (functionality) | PASS (gas 4090372): a second plugin with a different selector still installs; the colliding install reverts and the legitimate binding stays; cancel pays the owner 1000000000000000000000 STREAM and leaves the proxy at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `installPlugin`. "Go to the fix" stops on the `PRBProxyRegistry_PluginMethodCollision` revert.
