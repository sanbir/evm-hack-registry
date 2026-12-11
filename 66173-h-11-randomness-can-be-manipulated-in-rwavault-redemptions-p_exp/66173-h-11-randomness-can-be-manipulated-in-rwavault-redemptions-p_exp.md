# Regnum Aurum: Bob redeposits the NFT he did not want and the next VRF word gives him Alice's NFT

> **Vulnerability classes:** `vuln/logic/missing-check` · `vuln/logic/incorrect-state-transition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob holds Alice's NFT 2. The random draw he rejected, NFT 1, is back in the vault |
| **Vulnerable contract** | `RWAVault.depositAsset` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, optimizer 200 |
| **Bug class** | No cooldown between redeem and deposit of the same NFT |

## TL;DR

`redeemNFT` draws an index from the current VRF word, sends that NFT to the caller, and requests a new word. `depositAsset` pushes any approved id, including the one just redeemed. Bob deposits NFT 1, Alice deposits NFT 2. The first word selects NFT 1. Bob redeposits it. The consumer's next fixed word selects NFT 2. Bob redeems it. He did not choose the words. He chose to roll again. There is no profit token. The harm is who holds NFT 2.

## Background

Pashov Audit Group, Regnum Aurum, May 2025, finding H-11. The vault uses Chainlink VRF to pick an NFT on redemption. The published test loops `redeemNFT`, `depositAsset`, and `fulfillRandomWords` until the id is 2. The recommendation is a cooldown on re-deposit. This run uses a two-word consumer so the loop is deterministic. The words are stored in the consumer constructor, not passed by Bob.

## The vulnerable code

```solidity
rwa.transferFrom(msg.sender, address(this), id);
ids.push(id); // @> VULN: a just-redeemed id is accepted. No cooldown is stored.
```

```diff
  rwa.transferFrom(msg.sender, address(this), id);
+ require(block.timestamp > redeemedAt[id] + cooldown, "cooldown");
  ids.push(id);
```

## Root cause

Redemption and deposit are separate and neither one records that this id was just drawn. A new VRF word changes the index. Putting the unwanted id back into the array lets the caller sample again.

## Preconditions

- The vault holds at least two NFTs. Here, Bob's 1 and Alice's 2.
- A VRF word is already available, and a later fulfillment changes the selection.
- The caller can approve and deposit the NFT they just received.

## Attack walkthrough

1. Bob deposits NFT 1. Alice deposits NFT 2. The array is `[1, 2]`. Word 0 selects index 0, NFT 1.
2. Bob redeems NFT 1, approves the vault, and deposits it again.
3. The consumer fulfills the next word. The array is `[2, 1]` and the new index is Alice's NFT.
4. The loop stops. Bob redeems NFT 2.
5. `ownerOf(2)` is Bob. `ownerOf(1)` is the vault. `spins` is at least 1.

## Diagrams

```mermaid
flowchart TD
    A["Bob deposits NFT 1 and Alice deposits NFT 2"] --> B["First VRF word selects NFT 1"]
    B --> C["Bob redeems NFT 1"]
    C --> D["VULN: depositAsset accepts that same id"]
    D --> E["Next VRF word selects NFT 2"]
    E --> F["Bob redeems NFT 2 and Alice's id is gone"]
```

## Impact

Alice no longer owns NFT 2. Bob does. NFT 1, the draw he rejected, is the one left in the vault. A cooldown on `depositAsset` would have reverted the redeposit, so he could not sample a second word in this transaction. The native profit is 0 because the loss is the NFT, not an ETH balance.

## Remediation

Record the redemption time of each id and reject `depositAsset` until a cooldown has passed, which is the report's recommendation.

## Fix

**Start a re-deposit cooldown on every redeemed NFT.** `redeemNFT()` now stores
`redepositUnlockAt[id] = block.timestamp + REDEPOSIT_COOLDOWN` (1 day) for the id it hands out, and
`depositAsset()` rejects that id until the unlock time. The new mapping is appended after the
vault's last state variable and `REDEPOSIT_COOLDOWN` is a constant; no function signature changes.

```diff
     uint256[] public ids;
+    uint256 public constant REDEPOSIT_COOLDOWN = 1 days;
+    mapping(uint256 => uint256) public redepositUnlockAt; // FIX: earliest time a redeemed id may be deposited again
 
     function depositAsset(uint256 id) external {
+        require(block.timestamp >= redepositUnlockAt[id], "redeposit cooldown"); // FIX: no re-roll right after a redeem
         rwa.transferFrom(msg.sender, address(this), id);
-        ids.push(id); // @> VULN: a just-redeemed id is accepted. No cooldown is stored.
+        ids.push(id);
     }
 
     function redeemNFT() external returns (uint256 id) {
         uint256 index = vrf.word() % ids.length;
         id = ids[index];
         ids[index] = ids[ids.length - 1];
         ids.pop();
+        redepositUnlockAt[id] = block.timestamp + REDEPOSIT_COOLDOWN; // FIX: start the re-deposit cooldown
         rwa.transferFrom(address(this), msg.sender, id); // S4
         vrf.requestRandomWords();
     }
```

**Why it stops the exploit.** The attack needs Bob to put the draw he rejected, NFT 1, straight
back into the vault so the next VRF word is drawn over `[2, 1]`. With the fix, his first
`redeemNFT()` sets `redepositUnlockAt[1]` one day ahead, and the redeposit in the same
transaction reverts with `redeposit cooldown`. `run()` is rolled back: no second word is drawn,
`spins` stays 0 and Bob never receives NFT 2. Bob's and Alice's first deposits pass the check
because neither id had been redeemed.

**Provenance.** This is Pashov Audit Group's recommendation for H-11 (a cooldown on NFT
re-deposits after redemption), as summarised in the
[AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.md).
The original 2025-05-06 report is no longer in `pashov/audits`, so no fix log or fix commit could
be checked. A later public copy of `RWAVault`
([GuardianOrg/RAAC-Core-Contracts-Bounty-Contest](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/main/contracts/core/vaults/RWAVault.sol))
has no re-deposit cooldown; it charges a mint fee on deposit, burns shares on redeem and makes
`redeemNFT` take the expected adapter and token id, which this model does not have. The patch
stores an unlock time rather than the redeem time (as in the sketch under "The vulnerable code"),
so ids that were never redeemed pass unchanged and an id redeemed at timestamp 0 is still covered.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.sol](patch/src/test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.sol);
[test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_patch.sol](test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_patch.sol)
runs the same `Exploit` against it.

```bash
cd 66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bob_rolls_until_he_receives_alices_nft` (control, original code) | PASS: first rejected id 1, at least one re-roll, Bob owns NFT 2, the vault holds NFT 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `redeposit cooldown`; Bob does not own NFT 2, `spins` 0, nothing recorded |
| `test_patched_aliceNftStaysInVault` (the same steps one by one) | PASS: Bob redeems NFT 1, its redeposit reverts, NFT 2 stays in the vault |
| `test_patched_depositRedeemAndRedepositAfterCooldown` (functionality) | PASS: fresh deposits and a redeem work; the redeposit reverts 1 s before the unlock and succeeds at it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the cooldown check in
`depositAsset` that rejects Bob's redeposit of NFT 1.

## How to reproduce

```bash
cd 66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_exp
forge test -vv
```

`test_bob_rolls_until_he_receives_alices_nft` asserts the first rejected id is 1, at least one retry, Bob owns 2, and the vault owns 1.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Report test setup: https://gist.github.com/0xbtk/0c1f5e75815d2cf02d3437cbded026ff
