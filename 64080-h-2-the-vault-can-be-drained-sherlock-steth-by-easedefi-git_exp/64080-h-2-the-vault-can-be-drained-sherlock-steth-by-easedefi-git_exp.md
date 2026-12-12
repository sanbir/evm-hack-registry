# stETH: The (untrusted) vault owner calls stakeNxm to deposit the vault's 1000 NXM into a Nexus st

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git.md -->

## Root cause

The (untrusted) vault owner calls stakeNxm to deposit the vault's 1000 NXM into a Nexus staking NFT the owner keeps, then withdraws the stake — draining the vault: vault wNXM/NXM go to 0 and the attacker EOA gains 1000 NXM.

```solidity
        nxm.approve(nxmMaster.getLatestAddress("TC"), _amount);

        IStakingPool pool = IStakingPool(_poolAddress);
        uint256 tokenId = pool.depositTo(_amount, _trancheId, _requestTokenId, address(this)); // @> no `require(stakingNFT.ownerOf(tokenId)==address(this))`: stake is credited to the attacker-owned requestTokenId, draining the vault

        // if new nft token is minted we need to keep track of
```

## Why it's exploitable here

The (untrusted) vault owner calls stakeNxm to deposit the vault's 1000 NXM into a Nexus staking NFT the owner keeps, then withdraws the stake — draining the vault: vault wNXM/NXM go to 0 and the attacker EOA gains 1000 NXM.

## Attack path

```mermaid
flowchart TD
  S0["Seed token-to-pool mapping"]
  S1["Stake vault NXM into Nexus pool"]
  S2["Record new staking NFT id"]
  S3["Load token's tranche list"]
  S4["Append tranche to token"]
  H["The (untrusted) vault owner calls stakeNxm to deposit the vault's 1000"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xaf38a9c57e…`:

1. **L307** — Seed token-to-pool mapping: Setup: registers a seed staking NFT and its Nexus pool so the vault can later manage that stake.
2. **L322** — Stake vault NXM into Nexus pool: Root-cause bug: the untrusted vault owner calls `stakeNxm` to deposit the vault's NXM into a Nexus staking position, then withdraws it and drains the vault.
3. **L328** — Record new staking NFT id: Stores the minted Nexus staking token id — the position the owner later unstakes to pull the NXM out.
4. **L333** — Load token's tranche list: Reads the recorded tranches for this staking token id while bookkeeping the deposit.
5. **L337** — Append tranche to token: Records the tranche the vault's NXM was staked into for this token id.
6. **L353** — Token-to-pool mapping state: Setup: maps each staking NFT id to its Nexus pool.
7. **L354** — Token-to-tranches mapping state: Setup: maps each staking NFT id to the tranche ids its stake covers.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **The (untrusted) vault owner calls stakeNxm to deposit the vault's 1000 NXM into a Nexus staking NFT the owner keeps, then withdraws the stak**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Require the vault to own the staking NFT it stakes into.** `_stakeNxm()` now checks
`stakingNFT.ownerOf(tokenId) == address(this)` right after `pool.depositTo(...)`. That is the
only change: storage layout, `stakeNxm`'s interface and the `onlyOwner` gate stay the same. This
is the fix EaseDeFi shipped
([stNXM-Contracts commit beea701](https://github.com/EaseDeFi/stNXM-Contracts/commit/beea701e46d16e9b68bbe61bf75efba406191895)).

```diff
         IStakingPool pool = IStakingPool(_poolAddress);
-        uint256 tokenId = pool.depositTo(_amount, _trancheId, _requestTokenId, address(this)); // @> no `require(stakingNFT.ownerOf(tokenId)==address(this))`: stake is credited to the attacker-owned requestTokenId, draining the vault
-
+        uint256 tokenId = pool.depositTo(_amount, _trancheId, _requestTokenId, address(this));
+        require(stakingNFT.ownerOf(tokenId) == address(this), "Token is not owned by stNXM vault."); // FIX: the vault must own the staking NFT it staked into
         // if new nft token is minted we need to keep track of
         // tokenId and poolAddress in order to calculate assets
         // under management
```

**Why it stops the exploit.** Nexus' `depositTo()` only requires the vault to be owner or
approved for `requestTokenId`, and credits the stake to whoever owns that token. In the attack
the owner keeps staking NFT 105, approves the vault for it, and calls
`stakeNxm(1000e18, 8, 105)`. With the fix, `ownerOf(105)` returns the attacker's address, not
the vault's, so the call reverts with `Token is not owned by stNXM vault.`. The revert undoes
the unwrap and the deposit: no stake is credited to token 105, the attacker's later
`withdraw(105)` pays 0 NXM, and the vault keeps its 1000 wNXM. Staking into a token the vault
owns passes the check as before.

**Provenance.** The Sherlock issue
([#127](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging/issues/127))
recommended checking `stakingNFT.ownerOf(_requestTokenId) == address(this)` before
`depositTo()`. EaseDeFi instead checked the returned `tokenId` after the deposit (commit
beea701), which also covers a newly minted token. The patch takes that one line of the commit
(the commit also adds a `stakingNFT` constant, which the synthetic already has as a member);
the commit's other changes (a stake check in `removeTokenIdAtIndex`, oracle and DEX TODOs)
address other findings. The `require` replaces the blank line after `depositTo`, as in the
commit, so no other line moves.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git.sol](patch/src/test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git.sol);
[test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git_patch.sol](test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_ownerDrainsVaultIntoOwnedStakingNFT` (control, original code) | PASS: vault goes from 1000 wNXM to 0, attacker EOA gains 1000 NXM |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Token is not owned by stNXM vault.`; replayed step by step, nothing is staked on token 105, the attacker gets 0 NXM and the vault keeps 1000 wNXM |
| `test_patched_stakeIntoVaultOwnedTokenStillWorks` (functionality) | PASS: three stakes into a vault-owned token total 1000 NXM, tranches 8 and 9 booked once each, withdrawal returns 1000 NXM to the vault |
| `test_patched_onlyOwnerStillEnforced` (functionality) | PASS: a non-owner still gets `only owner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the new ownership check, which
reverts.
