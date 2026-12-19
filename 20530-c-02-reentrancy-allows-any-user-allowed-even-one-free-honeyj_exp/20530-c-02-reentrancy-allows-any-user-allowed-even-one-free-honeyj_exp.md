# BearCave: reentrancy in claim mints the whole HoneyJar supply for free

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-03-01-BearCave.md -->

## Root cause

HoneyBox.claim mints HoneyJar NFTs (via honeyJar.batchMint -> _safeMint, an unsafe external call to the recipient's onERC721Received) BEFORE it updates claimed[bundleId_] and before it records the claim in the Gatekeeper. An attacker entitled to exactly ONE free HoneyJar re-enters claim from the onERC721Received callback; each re-entry sees stale claimed/gatekeeper state so _getNumClaimable keeps returning the full entitlement and _canMintHoneyJar only bounds against the live minted supply. The attacker mints the entire maxHoneyJar supply (10) to himself for free, paying nothing.

```solidity
        // If for some reason this fails, GG no honeyJar for you
        _mintHoneyJarForBear(msg.sender, bundleId_, numClaim); // @> VULN (this line)
```

## Why it's exploitable here

HoneyBox.claim mints HoneyJar NFTs (via honeyJar.batchMint -> _safeMint, an unsafe external call to the recipient's onERC721Received) BEFORE it updates claimed[bundleId_] and before it records the claim in the Gatekeeper. An attacker entitled to exactly ONE free HoneyJar re-enters claim from the onERC721Received callback; each re-entry sees stale claimed/gatekeeper state so _getNumClaimable keeps returning the full entitlement and _canMintHoneyJar only bounds against the live minted supply. The attacker mints the entire maxHoneyJar supply (10) to himself for free, paying nothing.

## Attack path

```mermaid
flowchart TD
  S0["Setup: bundle mint config"]
  S1["Claim mints via unsafe safeMint"]
  S2["Claimable recomputed each call"]
  S3["Mint runs before accounting"]
  S4["safeMint re-enters claim early"]
  H["HoneyBox.claim mints HoneyJar NFTs (via honeyJar.batchMint -"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L151** — Setup: bundle mint config: Setup: the bundle is configured with a maxHoneyJar supply cap of 10.
2. **L175** — Claim mints via unsafe safeMint: claim mints HoneyJar NFTs through _safeMint, which calls the recipient's onERC721Received callback.
3. **L190** — Claimable recomputed each call: The number of claimable jars is recomputed from claimed/gatekeeper state on every entry.
4. **L198** — Mint runs before accounting: The mint executes before claimed[bundleId] and the gatekeeper record are updated.
5. **L199** — safeMint re-enters claim early: Root cause: the unsafe _safeMint fires the attacker's onERC721Received, which re-enters claim before claimed/gatekeeper state is written.
6. **L203** — Accounting update comes too late: Each re-entry sees stale state, so _getNumClaimable keeps returning the full entitlement before this line ever runs.
7. **L212** — Whole supply minted for free: The attacker, entitled to one jar, recursively mints the entire maxHoneyJar supply of 10 to himself.
8. **L221** — 10 NFTs stolen at zero cost: All 10 HoneyJar NFTs are minted for free, paying nothing — a full free-mint of the bundle.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Record the HoneyJar claim before minting.** `claim` writes `claimed[bundleId_]` and calls `gatekeeper.addClaimed` before `_mintHoneyJarForBear`. Storage layout and the external interface stay as they are. This is the ordering 0xHoneyJar shipped in `HibernationDen.claim` ([bear-cave @ 89186ce](https://github.com/0xHoneyJar/bear-cave/blob/89186ce4a7b83a668a0881de8ad6531195275741/src/HibernationDen.sol#L603-L625)). That function also carries solmate's `nonReentrant`; this patch leaves the guard off.

```diff
        _canMintHoneyJar(bundleId_, numClaim); // Validating here because numClaims can change

-        // If for some reason this fails, GG no honeyJar for you
-        _mintHoneyJarForBear(msg.sender, bundleId_, numClaim); // @> VULN: unsafe safeMint external call re-enters `claim` BEFORE the `claimed` / gatekeeper accounting below
-
        claimed[bundleId_] += numClaim;
        // Can be combined with "claim" call above, but keeping separate to separate view + modification on gatekeeper
        gatekeeper.addClaimed(bundleId_, gateId, numClaim, proof);

+        // If for some reason this fails, GG no honeyJar for you
+        _mintHoneyJarForBear(msg.sender, bundleId_, numClaim);
```

**Why it stops the exploit.** The attacker's gate allows 1 jar. `addClaimed` records that 1 before `batchMint` reaches `onERC721Received`. The callback calls `claim` again, `_getNumClaimable` reads the spent gate and returns 0, and the inner call mints nothing. `run()` then sees 1 HoneyJar, so `require(minted == MAX_HONEYJAR)` reverts with `did not mint full supply`. The revert rolls the run back: balance 0, `totalMinted` 0, `claimed` 0, gate claimed 0.

**Provenance.** Pashov C-02 recommended Checks-Effects-Interactions or a `nonReentrant` modifier ([2023-03-01 BearCave](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-03-01-BearCave.md)). The shipped `HibernationDen.claim` does both: solmate `nonReentrant`, then `claimed +=` and `gatekeeper.addClaimed` before `_mintHoneyJarForBear`. This patch applies that reorder. The synthetic `Gatekeeper` has no consumed-proof map; `_getNumClaimable` reads `claimedForGate`, which `addClaimed` updates, so moving that call above the mint is what makes the re-entry return 0. The guard is left off because this file has no `ReentrancyGuard` base, and a re-entering claim of a fresh gate of max 1 already mints exactly 1 jar. The comment above `claim` now describes that accounting.

**Verified with Foundry.** The patched copy is
[patch/src/test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj.sol](patch/src/test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj.sol).
[test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj_patch.sol](test/20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj_patch.sol)
runs the same `Exploit` against it. The control is the original test.

```bash
cd 20530-c-02-reentrancy-allows-any-user-allowed-even-one-free-honeyj_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reentrancy_mintsFullSupplyForFree` (control, original code) | PASS: entitled to 1, minted 10, profit 10 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `did not mint full supply`; balance 0, total minted 0, claimed 0, gate claimed 0 |
| `test_patched_claimsStayWithinTheGate` (honest claims and one re-entry) | PASS: an EOA's first claim mints 1 and the next returns 0; a gate of 3 mints 3; a contract wallet mints 2; a callback that re-enters until 10 jars exist receives 1; total minted 7 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `claim`. "Go to the fix" stops on `gatekeeper.addClaimed`, which now runs before the mint.
