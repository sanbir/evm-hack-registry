# Heurist — partnerFreeMint reenters before lastMinted is set

> **Vulnerability classes:** vuln/reentrancy/single-function

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_exp.sol](test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — one call mints **2** NFTs and pays **2** reward tokens. The 24h limit allows **1** |
| **Protocol** | Heurist `partnerFreeMint` |
| **Vulnerable code** | `lastMinted[msg.sender] = ...` after `_safeMint` |
| **Bug class** | Checks-effects-interactions. The stamp is the effect and it is last |
| **Finding** | Zokyo — Heurist · id 37689 |
| **Report** | [Zokyo Heurist, 1 Jul 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-07-01-Heurist.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown.md) |
| **Status** | The report says the client moved the `lastMinted` write before `_safeMint` and later added a reentrancy guard. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`partnerFreeMint` calls `_safeMint` and only then writes `lastMinted`. `_safeMint` calls `onERC721Received`. The receiver calls `partnerFreeMint` again. `lastMinted` is still zero, so the 24h check passes. Two NFTs are minted and **2** reward tokens are paid.

Writing `lastMinted` before `_safeMint` makes the reentered call revert. Only **1** token is paid and token id **2** is never created. `run()` does not warp.

## The vulnerable code

```solidity
_safeMint(to);
// @> VULN: lastMinted is written after _safeMint, so the receiver reenters inside the 24h window
lastMinted[msg.sender] = block.timestamp == 0 ? 1 : block.timestamp;
```

## Root cause

The report says `_safeMint` runs before `lastMinted` is updated, so a contract receiver can reenter and bypass the 24 hour limit.

## Preconditions

- The caller holds a partner NFT.
- `lastMinted` for that caller is zero.
- The treasury holds **2** reward tokens.
- The mint recipient is a contract.

## Attack walkthrough

1. `partnerFreeMint` passes the 24h check and calls `_safeMint`.
2. The first reward token is transferred. `onERC721Received` runs.
3. The receiver calls `partnerFreeMint` again. The stamp is still zero.
4. A second NFT and a second reward token are paid.
5. Both frames then write `lastMinted`. The caller holds **2** tokens.

## Diagrams

```mermaid
flowchart TD
  A["partnerFreeMint passes the 24h check"] --> B["_safeMint pays 1 token"]
  B --> C["onERC721Received reenters"]
  C --> D["Second mint also sees a zero stamp"]
  D --> E["lastMinted is written after both mints"]
  E --> F["Caller holds 2 tokens"]
```

## Impact

One partner holder mints twice and takes **1** extra reward token. The 24h limit never gets a chance to reject the second mint.

## Remediation

Update `lastMinted` before `_safeMint`, as the report's fix does.

## Fix

**Write lastMinted before _safeMint in partnerFreeMint.** The stamp moves from after `_safeMint`
to right after the two checks, so the caller's 24h window is recorded before the receiver gets
control. Nothing else changes: same storage layout, same interface, same `_safeMint`. This is the
fix Heurist shipped in commit `a27af000`, as recorded in the
[Zokyo report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-07-01-Heurist.md).

```diff
     function partnerFreeMint(address to) external {
         require(partner.balanceOf(msg.sender) > 0, "partner");
         require(lastMinted[msg.sender] == 0 || block.timestamp >= lastMinted[msg.sender] + 1 days, "24h");
-        _safeMint(to);
-        // @> VULN: lastMinted is written after _safeMint, so the receiver reenters inside the 24h window
+        // FIX: write lastMinted before _safeMint (checks-effects-interactions), so a reentrant call fails the 24h check
         lastMinted[msg.sender] = block.timestamp == 0 ? 1 : block.timestamp;
+        _safeMint(to);
     }
```

**Why it stops the exploit.** The attack needs the reentered `partnerFreeMint` to see a zero
`lastMinted`. With the fix the stamp is already written when `onERC721Received` reenters, so the
24h `require` fails with `24h`. The Exploit's callback does not catch it, so the revert unwinds
the first mint too: `run()` reverts, no NFT is minted and the Collection keeps both **2** RWD.

**Provenance.** Zokyo recommended updating `lastMinted` before `_safeMint`; the report says
Heurist did this in commit `a27af000` and later also put its existing `nonReentrant` modifier on
the function at the auditor's suggestion. The Heurist repository is not public, so the commit
could not be inspected. The patch applies the reorder only: it removes the root cause on its own,
and the PoC's `Collection` has no reentrancy guard to reuse.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown.sol](patch/src/test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown.sol);
[test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_patch.sol](test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reenters_before_last_minted_is_set` (control, original code) | PASS: 2 NFTs minted, 2 RWD received, Collection treasury empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `24h`; no NFT minted, Exploit holds 0 RWD, Collection keeps 2 RWD |
| `test_patched_partnerMintOncePer24h` (functionality) | PASS: first mint pays 1 RWD and stamps `lastMinted`; a second mint 1 second short of 24h reverts with `24h`; a mint at exactly 24h pays the second RWD |
| `test_patched_nonPartnerRejected` (functionality) | PASS: a caller without a partner NFT is still refused with `partner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `partnerFreeMint`. "Go to the fix" stops on the stamp that is now
written before `_safeMint`; the walkthrough ends on the 24h check that reverts on reentry.

## How to reproduce

```bash
cd evm-hack-registry/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_exp
forge test -vv
```

## Sources

- AuditVault finding 37689
- Zokyo, Heurist, 1 July 2024, `partnerFreeMint`, fix commit noted as `a27af000`
