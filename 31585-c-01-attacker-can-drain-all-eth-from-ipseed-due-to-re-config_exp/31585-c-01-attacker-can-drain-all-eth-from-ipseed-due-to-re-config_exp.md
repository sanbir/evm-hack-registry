# Catalyst: an empty projectId lets the creator reprice IPSeed and drain its ETH

> **Vulnerability classes:** `vuln/logic/incorrect-state-transition` · `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 tokens minted at price 0 are sold for the 10 ETH already held by IPSeed. IPSeed ends at 0 |
| **Vulnerable contract** | `IPSeed.spawn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the creator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | `TokenAlreadyExists` only trips when `projectId` is non-empty |

## TL;DR

`spawn` rejects a token only after `projectId` is non-empty. The creator spawns with an empty project id and curve parameters of 0, mints 10 tokens for 0 ETH, then spawns the same `tokenId` again with a 1 ETH sell price. Selling those tokens pays out the 10 ETH IPSeed was holding for other buyers. The contract balance is 0.

## The vulnerable code

```solidity
if (bytes(tokenMeta[tokenId].projectId).length > 0) { // @> VULN: an empty projectId never trips TokenAlreadyExists, so tokenId can be spawned again
    revert TokenAlreadyExists();
}
```

```diff
- if (bytes(tokenMeta[tokenId].projectId).length > 0) revert TokenAlreadyExists();
+ require(bytes(projectId).length > 0, "empty project");
+ if (bytes(tokenMeta[tokenId].projectId).length > 0) revert TokenAlreadyExists();
```

## Root cause

The existence check reads the stored `projectId`, and the attack keeps that string empty. Curve parameters are part of the metadata write, so the second spawn changes the price of tokens that were minted for free.

## Preconditions

- `tokenId` is `keccak256(creator, "")`, so both spawns use the same id.
- Curve parameters of 0 make `getBuyPrice` return 0.
- IPSeed already holds 10 ETH from other buyers.
- The second spawn sets curve parameters to 1 ETH per token.

## Attack walkthrough

1. Spawn with an empty project id and zero parameters.
2. `TokenAlreadyExists` does not fire.
3. Mint 10 tokens. The price check is `msg.value == 0`.
4. Spawn the same id again with parameters of 1 ETH.
5. Sell 10 tokens. `getSellPrice` pays 10 ETH.
6. The creator holds 10 ETH. IPSeed holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Spawn with empty projectId and curve parameters 0"] --> B["VULN guard sees an empty projectId and allows the write"]
    B --> C["Mint 10 tokens for 0 ETH"]
    C --> D["Spawn the same tokenId again with a 1 ETH sell price"]
    D --> E["Sell 10 tokens against the 10 ETH already in IPSeed"]
    E --> F["Creator holds 10 ETH. IPSeed holds 0"]
```

## Impact

Buyers who funded IPSeed lose the 10 ETH. The creator paid nothing for the tokens that were sold. Requiring a non-empty `projectId` on the first spawn makes the second call hit `TokenAlreadyExists`.

## Fix

**Require a non-empty projectId when a token is spawned.** `spawn` now reverts with
`empty project` when `projectId` is empty. The stored `projectId` is then never empty, so the
existing `TokenAlreadyExists` check rejects every second spawn of a `tokenId`. The only other
changed line is the comment on that check; storage layout and interface are unchanged.

```diff
         if (tokenId != computeTokenId(msg.sender, projectId)) {
             revert InvalidTokenId();
         }
-        if (bytes(tokenMeta[tokenId].projectId).length > 0) { // @> VULN: an empty projectId never trips TokenAlreadyExists, so tokenId can be spawned again
+        if (bytes(tokenMeta[tokenId].projectId).length > 0) { // stored projectId is never empty now (FIX below), so a second spawn reverts here
             revert TokenAlreadyExists();
         }
-        // FIX: require(bytes(projectId).length > 0, "empty project");
+        require(bytes(projectId).length > 0, "empty project"); // FIX: no spawn with an empty projectId
         Metadata memory newMetadata = Metadata(sourcer, sourcer, name, symbol, projectId, curve, curveParameters);
         tokenMeta[tokenId] = newMetadata;
```

**Why it stops the exploit.** The attack needs to spawn the same `tokenId` twice: once at price
0 to mint for free, then at 1 ETH to sell. With the fix the first spawn, with an empty
`projectId`, reverts with `empty project`, so the free mint, the second spawn and the sell never
run and the creator gets 0 ETH. The same trick with a non-empty `projectId` also fails: the
second spawn hits `TokenAlreadyExists`, the curve parameters stay 0 and the 10 free tokens sell
for 0, while IPSeed keeps its 10 ETH.

**Provenance.** Pashov Audit Group's recommendation for C-01: disallow re-configuring a
`tokenId`, for example by requiring a non-empty `projectId`
([report](https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md)).
The report lists a fixes-review commit (`0dc2ee3`) in `moleculeprotocol/desci-ecosystem`, but
that repository is not public, so the change Molecule shipped could not be checked; the patch
implements the recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config.sol](patch/src/test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config.sol);
[test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config_patch.sol](test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reconfigure_then_sell_drains_eth` (control, original code) | PASS: 10 tokens minted at price 0, creator receives 10 ETH, IPSeed ends at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `empty project`; no tokens minted, IPSeed keeps its 10 ETH, creator gets 0 |
| `test_patched_respawnWithProjectIdReverts` (same trick, non-empty projectId) | PASS: second spawn reverts with `TokenAlreadyExists`; 10 free tokens sell for 0, IPSeed keeps 10 ETH |
| `test_patched_spawnMintSellStillWork` (functionality) | PASS: spawn at 1 ETH, buy 2 tokens for 2 ETH, sell them back for 2 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed IPSeed. "Go to the fix" stops on the `require` in `spawn` that now
reverts.

## How to reproduce

```bash
cd 31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config.md
- Pashov Catalyst review: https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md
- Reviewed tree: https://github.com/moleculeprotocol/desci-ecosystem/tree/e7980268004251020b47ba450c3c684dc0f38247
