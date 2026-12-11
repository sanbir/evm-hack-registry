# Heurist — one partner NFT mints again after each transfer

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_exp.sol](test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — partner token **1** mints **3** times in one block and takes **3** reward tokens. The per-id limit allows **1** |
| **Protocol** | Heurist `partnerFreeMint` |
| **Vulnerable code** | `lastMinted[msg.sender]` |
| **Bug class** | The 24h limit is stored per wallet, not per partner token id |
| **Finding** | Zokyo — Heurist · id 37688 |
| **Report** | [Zokyo Heurist, 1 Jul 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-07-01-Heurist.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo.md) |
| **Status** | The report says the issue was resolved by tracking each partner token id. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`partnerFreeMint` requires the caller to hold some partner NFT and stamps `lastMinted` on the caller. It never reads the token id. Transferring partner token **1** to a new wallet gives that wallet a zero stamp, so it can mint immediately. Three wallets mint. The treasury pays **3** reward tokens. A version that stamps the token id reverts the second mint, and **2** tokens stay in the treasury. `run()` does not warp.

## The vulnerable code

```solidity
require(partner.balanceOf(msg.sender) > 0, "partner");
require(lastMinted[msg.sender] == 0 || block.timestamp >= lastMinted[msg.sender] + 1 days, "24h");
// @> VULN: lastMinted is per wallet, so the partner token id is never checked
lastMinted[msg.sender] = block.timestamp == 0 ? 1 : block.timestamp;
```

## Root cause

The report says users transfer the partner NFT between wallets because the contract does not record which token id was used.

## Preconditions

- One partner NFT, id **1**.
- The treasury holds **3** reward tokens, one per mint.
- No wallet has minted yet, so no 24h wait is required for a fresh address.

## Attack walkthrough

1. The first wallet calls `partnerFreeMint` and receives **1** reward token.
2. It transfers partner token **1** to a second wallet.
3. The second wallet mints and forwards the same token to a third wallet.
4. The third wallet mints. `minted` is **3**. The caller holds **3** reward tokens.

## Diagrams

```mermaid
flowchart TD
  A["Wallet A holds partner token 1"] --> B["A mints and is stamped"]
  B --> C["Token 1 moves to wallet B"]
  C --> D["B has no stamp and mints"]
  D --> E["Token 1 moves to wallet C"]
  E --> F["C mints"]
  F --> G["3 reward tokens paid, fair amount is 1"]
```

## Impact

One partner NFT produces three free mints and drains **2** extra reward tokens from the treasury.

## Remediation

Store the last mint time under the partner token id, and require the caller to own that id.

## Fix

**Key the 24h free-mint limit by the partner token id.** `partnerFreeMint` takes the partner
token id, requires the caller to own it, and stamps `lastMinted[partnerTokenId]` instead of
`lastMinted[msg.sender]`. `lastMinted` keeps its slot; only its key type changes. This is the fix
Heurist shipped in zkImagine-NFT ([commit 7e99122](https://github.com/heurist-network/zkImagine-NFT/commit/7e99122577305c1b005b70d9bc50ff7d14a1b5e2),
"using token id in partnerNFT to limit the PartnerFreeMint").

```diff
-    mapping(address => uint256) public lastMinted;
+    mapping(uint256 => uint256) public lastMinted;
 ...
-    function partnerFreeMint(address to) external {
-        require(partner.balanceOf(msg.sender) > 0, "partner");
-        require(lastMinted[msg.sender] == 0 || block.timestamp >= lastMinted[msg.sender] + 1 days, "24h");
-        // @> VULN: lastMinted is per wallet, so the partner token id is never checked
-        lastMinted[msg.sender] = block.timestamp == 0 ? 1 : block.timestamp;
+    function partnerFreeMint(address to, uint256 partnerTokenId) external {
+        require(partner.ownerOf(partnerTokenId) == msg.sender, "partner");
+        require(lastMinted[partnerTokenId] == 0 || block.timestamp >= lastMinted[partnerTokenId] + 1 days, "24h");
+        // FIX: the 24h limit is keyed by the partner token id, so a new holder of the same id must wait
+        lastMinted[partnerTokenId] = block.timestamp == 0 ? 1 : block.timestamp;
         minted += 1;
         reward.transfer(to, 1 ether);
     }
```

The function now needs the token id, so the patched copy of the PoC's `Wallet` and `Exploit` pass
id `1` in their mint calls. The attack sequence is otherwise the same:

```diff
-    function mint(address loot) external {
-        collection.partnerFreeMint(loot);
+    function mint(address loot, uint256 partnerTokenId) external {
+        collection.partnerFreeMint(loot, partnerTokenId);
     }
 ...
-        collection.partnerFreeMint(address(this));
+        collection.partnerFreeMint(address(this), 1);
         partner.transfer(address(second), 1);
-        second.mint(address(this));
+        second.mint(address(this), 1);
         second.give(address(third), 1);
-        third.mint(address(this));
+        third.mint(address(this), 1);
```

**Why it stops the exploit.** The attack relies on a fresh wallet having no stamp. With the fix
the stamp belongs to partner token 1, and the first mint sets `lastMinted[1]` in the same block.
When the second wallet mints with token 1, the `24h` check fails and the call reverts; `run()`
reverts with it. Nothing is minted (`minted` stays 0) and the treasury keeps all 3 reward tokens,
against 3 paid out on the original code.

**Provenance.** Zokyo recommended tracking each partner NFT id's last mint; the report marks the
issue Resolved. Heurist's commit adds a `partnerNFTtokenId` argument, checks
`ownerOf(tokenId)`, and keys `nextMint` by `[partnerNFTAddress][tokenId]`. The PoC's `Collection`
has a single partner contract, so the patch keys by the token id alone. Heurist checks that the
recipient `to` owns the id; the PoC's model checks the caller, so the patch keeps `msg.sender`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo.sol](patch/src/test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo.sol);
[test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_patch.sol](test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_partner_nft_mints_three_times` (control, original code) | PASS: 3 mints from partner token 1, 3 reward tokens paid, treasury empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `24h`; `minted` 0, treasury keeps 3, attacker holds 0 |
| `test_patched_transferDoesNotResetLimit` | PASS: after one mint, the new holder of token 1 is refused with `24h`; 1 paid, 2 stay |
| `test_patched_partnerFreeMintStillWorks` | PASS: holders of tokens 1 and 2 each mint; a non-owner is refused with `partner`; token 1 mints again for its new holder after 24h; 3 paid in total |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Collection`. "Go to the fix" stops on the `24h` check that rejects
the second wallet's mint.

## How to reproduce

```bash
cd evm-hack-registry/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_exp
forge test -vv
```

## Sources

- AuditVault finding 37688
- Zokyo, Heurist, 1 July 2024, `partnerFreeMint`
