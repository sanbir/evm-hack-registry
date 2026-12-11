# Sweep n Flip Bridge — Permanent failure to bridge wrapped ERC721

> **Vulnerability classes:** vuln/dos/frozen-funds · locked-funds · bridge-message-validation · royalty-edge-cases

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt). PoC:
> [test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende_exp.sol](test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — original NFT permanently locked; wrap cannot reverse-bridge |
| **Protocol** | Sweep n Flip Bridge |
| **Vulnerable code** | `Bridge._getPayload` / `_getPayloadMessage` — metadata from origin when bridging wrap |
| **Bug class** | Wrong metadata source for wrapped ERC721 → send always reverts on dest |
| **Finding** | Cantina — Sweep n Flip Bridge, Nov 2024 · #46493 · reporter **slowfi** |
| **Report** | [cantina_sweepnflip_bridge_november2024.pdf](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.md) |
| **Status** | Audit finding — fixed in snf-bridge-contracts-v1 PR 10 |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Bridging an origin NFT locks it on the source bridge and mints a wrap on the destination.
2. Reverse-bridging the wrap must read metadata from the **wrap** (which exists on dest).
3. The bug binds `IERC721Metadata` to the **origin** address, which has **no code** on dest.
4. `sendERC721UsingNative` always reverts on the wrap path → original NFT stays locked forever.

---

## The vulnerable code

```solidity
address originERC721Address =
    w.originAddress == address(0) ? ERC721Address_ : w.originAddress;
IERC721Metadata metadata = IERC721Metadata(originERC721Address); // @> VULN
metadata.name();
metadata.tokenURI(tokenIds_[i]);
```

**Fix:** use `currChainAddress_` (the wrap when bridging a wrap) for metadata.

---

## Root cause

Payload construction confuses origin vs current-chain addresses. Metadata must come from the contract that exists on the current chain.

## Preconditions

- User successfully bridged origin → wrap (origin locked on source).
- User attempts wrap → origin reverse bridge on the destination chain.
- Origin collection address is codeless on the destination.

## Attack walkthrough

1. Origin NFT locked in source bridge; wrap minted to user on dest.
2. User calls `sendERC721UsingNative(originChain, wrap, [id])`.
3. `_getPayload` queries `tokenURI` on the codeless origin address → revert.
4. **HARM:** wrap unredeemable; origin permanently locked in source bridge.

## Diagrams

```mermaid
flowchart TD
    A["User holds wrap on dest"] --> B["sendERC721UsingNative wrap"]
    B --> C{"Metadata source"}
    C -->|"BUG: origin address"| D["codeless on dest → revert"]
    C -->|"FIX: wrap address"| E["tokenURI succeeds"]
    D --> F["Origin NFT locked forever"]
    E --> G["Reverse bridge completes"]
```

## Impact

Permanent lock of original NFTs in the source bridge whenever users try to bridge wraps home.

## Fix

**Read the NFT metadata from the collection on the current chain.** In `_getPayload`, the
`IERC721Metadata` handle is bound to the wrap (`w.wrappedAddress`) when the input is a registered
wrap, and to the input collection otherwise. That is the only change: the storage layout, the
interface and the origin address the payload carries (`originERC721Address`) are as before.

```diff
         lastFailedToken = originERC721Address;
-        IERC721Metadata metadata = IERC721Metadata(originERC721Address); // @> VULN: metadata from ORIGIN even when bridging a wrap
+        IERC721Metadata metadata = IERC721Metadata(w.originAddress == address(0) ? ERC721Address_ : w.wrappedAddress); // FIX: metadata from the collection on THIS chain (the wrap when bridging a wrap)
 
         // These calls succeed for origin-on-source, REVERT for wrap-on-dest:
         metadata.name();
```

**Why it stops the exploit.** The lock happens because the reverse bridge of wrap #2 calls
`name()` / `tokenURI()` on the origin address `0xe0dB…D566`, which has no code on this chain, so
`sendERC721UsingNative` reverts every time. With the fix those calls go to the WERC721, which
answers, and the bridge takes custody of wrap #2: the reverse bridge goes through. The PoC's
`run()` asserts that the send must fail, so on the patched code `require(reverted, "wrap bridge
should revert")` is what reverts. Replaying the same call from the same holder afterwards, the
bridge owns wrap #2 and `lastSendSucceeded` is `true`.

**Provenance.** Cantina's recommendation for finding #46493: pass a `currChainAddress_` (the wrap
when bridging a wrap) to `_getPayloadMessage` and read `name`, `symbol`, `tokenURI` and the royalty
from it, while the message keeps the origin address. Sweep n' Flip reports the issue fixed in
`snf-bridge-contracts-v1` PR 10, but that repository is not public and Cantina notes it could not
compile and verify the fix, so the patch follows the recommendation. The reduced `Bridge` has no
royalty lookup and builds no outgoing message, so only the metadata binding changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.sol](patch/src/test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.sol);
[test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende_patch.sol](test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the wrap send reverts; wrap #2 stays with the user, origin #2 stays locked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `wrap bridge should revert`; the same send then succeeds, `tokenURI(2)` is read from the wrap and the bridge owns wrap #2 |
| `test_patched_originAndWrapBridgeWork` (functionality) | PASS: an origin collection still bridges with its own metadata; an honest holder bridges wraps #7 and #8 back; a send of a token the caller does not own still reverts with `NOT_OWNER` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed bridge. "Go to the fix" stops on the line that now binds the metadata
to the wrap.

## Sources

- [AuditVault finding #46493](https://github.com/Auditware/AuditVault/blob/main/findings/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.md)
- [Cantina report — Sweep n Flip Bridge (Nov 2024)](https://cdn.cantina.xyz/reports/cantina_sweepnflip_bridge_november2024.pdf)
- Reduced C2 synthetic from finding-quoted `getPayload` / `getPayloadMessage` fix diff
