# HYBUX: Attacker replays a legendary-rarity (weight-100) signature from one NFTStaking deployment 

> **Vulnerability classes:** vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate.md -->

## Root cause

Attacker replays a legendary-rarity (weight-100) signature from one NFTStaking deployment onto a second deployment sharing the signer, crediting a common (weight-1) NFT with legendary weight and claiming 100,000 REWARD-HYBUX — 100x the 1,000-token weight-1 baseline (a 99,000-token / 99x over-payment).

```solidity
        uint256[] memory _rarityWeightIndexes,
        bytes memory _signature
    ) internal {
        bytes32 hash = keccak256(abi.encode(_sender, _tokenIds, _rarityWeightIndexes)); // @> signature hash omits address(this): an authorization signed for one NFTStaking deployment is replayable on another sharing the signer
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", hash));
        require(_recover(digest, _signature) == signer, "invalid signature");
```

## Why it's exploitable here

Attacker replays a legendary-rarity (weight-100) signature from one NFTStaking deployment onto a second deployment sharing the signer, crediting a common (weight-1) NFT with legendary weight and claiming 100,000 REWARD-HYBUX — 100x the 1,000-token weight-1 baseline (a 99,000-token / 99x over-payment).

## Attack path

```mermaid
flowchart TD
  S0["Track who staked each token"]
  S1["Stake NFTs with signed rarity"]
  S2["Hash omits contract and chain"]
  S3["Verify signature against shared signer"]
  S4["Reward scales with rarity weight"]
  H["Attacker replays a legendary-rarity (weight-100) signature from one NF"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L109** — Track who staked each token: Setup: `stakerOf` records the owner of each staked tokenId, later used to attribute and pay rewards by rarity weight.
2. **L124** — Stake NFTs with signed rarity: `_stakeNFTs` takes the caller, token IDs, rarity weights and a `_signature` meant to authorize those weights.
3. **L133** — Hash omits contract and chain: Root cause: signed hash covers only sender, token IDs and rarity weights — no `address(this)` or chainId, so a signature from a sibling deployment replays here.
4. **L135** — Verify signature against shared signer: Checks the signature recovers to `signer`; because two deployments share that signer, a legendary-weight signature passes on both.
5. **L144** — Reward scales with rarity weight: `pendingRewards` computes payout from the token's stored rarity weight — inflate the weight and the payout inflates with it.
6. **L151** — Require the token is staked: Guards that the tokenId is actually staked before paying — passes for the attacker's cheaply-staked common NFT.
7. **L182** — 1000 tokens per weight unit: Setup: each weight unit pays 1000 REWARD-HYBUX, so a replayed weight-100 legendary yields 100,000 vs 1,000 for a real weight-1 common.

## Fix

**Bind the staking contract's address into the signed rarity hash.** `_stakeNFTs` hashes
`address(this)` together with the sender, token ids and rarity indexes before checking the
signer, so a rarity authorization is valid only on the NFTStaking deployment it was issued for.
That one line is the only change: the storage layout, the interface and the staking and reward
logic are as before.

```diff
     ) internal {
-        bytes32 hash = keccak256(abi.encode(_sender, _tokenIds, _rarityWeightIndexes)); // @> signature hash omits address(this): an authorization signed for one NFTStaking deployment is replayable on another sharing the signer
+        bytes32 hash = keccak256(abi.encode(_sender, _tokenIds, _rarityWeightIndexes, address(this))); // FIX: bind this deployment into the signed hash, so a signature for one NFTStaking does not validate on another
         bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", hash));
         require(_recover(digest, _signature) == signer, "invalid signature");
```

**Why it stops the exploit.** The attack reuses one signature on two deployments that share the
signer. With the contract's address in the hash, the digest on deployment B differs from the one
the signer approved for deployment A, so the replayed signature recovers to a different address
and the stake reverts with `invalid signature`: the common Grayboys #100 is not staked, no weight
is credited and the 100,000 REWARD-HYBUX claim never happens. The PoC's `Exploit` carries a
signature made for the old hash, which names no staking contract, so on the patched code it
already fails on its first stake (deployment A): `run()` reverts with `invalid signature`, the
attacker gets 0 REWARD-HYBUX and both reward pools keep 1,000,000. A signature made the patched
way for deployment A is accepted on A and rejected on B (second test below).

**Provenance.** Pashov Audit Group's recommendation for H-01 ([HYBUX security review,
2025-11-11](https://github.com/pashov/audits/blob/master/team/md/HYBUX-security-review_2025-11-11.md)):
add `address(this)` to the hash. The report marks the finding Resolved and names a fixes-review
commit (`3834eff`) in `hytopiagg/hybux-staking-audit`; that repository is not public, so the
shipped code could not be checked. The patch applies the recommended line verbatim.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate.sol](patch/src/test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate.sol);
[test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate_patch.sol](test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_crossContractSignatureReplay_inflatesRewards` (control, original code) | PASS: common #100 credited weight 100 on B, 100,000 REWARD-HYBUX claimed vs the 1,000 baseline |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `invalid signature`; no weight on A or B, attacker holds 0 REWARD-HYBUX, both pools keep 1,000,000 |
| `test_patched_signatureForAReplayedOnBReverts` (replay with a signature bound to A) | PASS: accepted on A (weight 100); on B reverts with `invalid signature`, weight 0, claim reverts `not staked` |
| `test_patched_honestStakeAndClaimWork` (functionality) | PASS: a signature issued for B stakes the common NFT (weight 1) and the claim pays 1,000 REWARD-HYBUX |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the hash that now includes
`address(this)`; the signer check right after it reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63684-h-01-cross-contract-signature-replay-allows-users-to-inflate_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Attacker replays a legendary-rarity (weight-100) signature from one NFTStaking deployment onto a second deployment sharing the signer, credi**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
