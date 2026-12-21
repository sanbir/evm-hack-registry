# Sapien: a stake signature is replayed into claimReward

> **Vulnerability classes:** vuln/auth/signature-replay · vuln/auth/signature-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62036-signature-replay-attack-possible-between-stake-unstake-and-r.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | One precomputed stake signature moves 1,000 SAPIEN out of the reward pool to the signed user |
| **Vulnerable contract** | `OrderHash.hashOrder` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Stake and reward orders share one packed hash with no nonce |

## TL;DR

verifyOrder hashes keccak256(abi.encodePacked(userWallet, amount, orderId)) for both staking and rewards. There is no action type and no used-order nonce. The signer key is held here. One signature over user 0x1111…1111, amount 1,000, and order ORDER_1000_1 is submitted to claimReward. The reward pool pays that user 1,000 SAPIEN. The control separates the hashes with a REWARD type tag, and the same signature pays 0.

## Background

Quantstamp's June 2025 Sapien review. SapienStaking and SapienRewards both recover keccak256(abi.encodePacked(userWallet, rewardAmount, orderId)). A signature requested for a stake is a valid reward claim, and nothing records the order as used. The client later switched both contracts to EIP-712 typed data. The signature in this run was produced offline with the held signer key 0x7099…79C8 and checked with ecrecover. No cheatcode signs it at runtime.

## The vulnerable code

```solidity
// @> VULN: stake and reward orders share this preimage. No type and no nonce.
return keccak256(abi.encodePacked(userWallet, amount, orderId));
```

## Root cause

The packed preimage does not name the action. A digest built for stakeDigest equals the digest claimReward recovers. The order is not marked used, so the signature is still valid on the second action.

## Preconditions

- The signer has signed user, amount 1,000, and order ORDER_1000_1 for a stake.
- The reward contract holds 1,000 SAPIEN.
- claimReward uses the same hash and does not store a nonce.

## Attack walkthrough

1. The stake digest and the reward digest are computed. They are equal.
2. The signed user holds 0. The reward pool holds 1,000.
3. claimReward is called with the precomputed signature. ecrecover returns the signer.
4. 1,000 SAPIEN moves to the signed user. The pool is empty.
5. On the control, the reward hash is prefixed with REWARD. The stake signature fails and the pool keeps 1,000.

## Diagrams

```mermaid
flowchart TD
    A["Signer signs user, 1000, and ORDER_1000_1 for a stake"] --> B["Stake digest equals the reward digest"]
    B --> C["VULN hash has no action type and no nonce"]
    C --> D["claimReward recovers the Sapien signer"]
    D --> E["1000 SAPIEN moves to the signed user"]
    E --> F["Reward pool is empty"]
    B --> G["Control prefixes the reward hash with REWARD"]
    G --> H["Same signature pays 0"]
```

## Impact

The signed user receives 1,000 SAPIEN from the reward pool. The signature was produced for a stake, not a reward claim. No stake tokens were deposited. The control rejects that signature and moves 0.

## Remediation

Hash a type tag, or an EIP-712 typehash, into the order, and store the digest once it has been used. A stake signature then fails inside claimReward.

## Fix

**Hash stake and reward orders as distinct EIP-712 typed data.** `claimReward` now recovers an EIP-712 `RewardClaim` digest under the `SapienRewards` domain (name, version `"1"`, `chainId`, `address(this)`). `stakeDigest` returns an EIP-712 `Stake` digest under the `SapienStaking` domain. Storage layout and the external interface stay the same; `OrderHash.hashOrder` is unchanged and is no longer what either action verifies. This is the fix Sapien shipped ([commit 4ba050c](https://github.com/Sapien-io/sapien-contracts/commit/4ba050c5db3fe00d6c39cad790a6d95834e2a624)).

```diff
     address public immutable signer;
     OrderHash public immutable hasher;
 
+    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
+        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
+    bytes32 private constant REWARD_CLAIM_TYPEHASH =
+        keccak256("RewardClaim(address userWallet,uint256 amount,bytes32 orderId)");
+
     constructor(RewardToken _token, address _signer, OrderHash _hasher) {
         token = _token;
         signer = _signer;
         hasher = _hasher;
     }

     function claimReward(address userWallet, uint256 amount, bytes32 orderId, uint8 v, bytes32 r, bytes32 s) external {
-        bytes32 messageHash = hasher.hashOrder(userWallet, amount, orderId);
+        bytes32 structHash = keccak256(abi.encode(REWARD_CLAIM_TYPEHASH, userWallet, amount, orderId));
+        bytes32 domainSeparator = keccak256(
+            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("SapienRewards"), keccak256("1"), block.chainid, address(this))
+        );
+        bytes32 messageHash = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
         address recovered = ecrecover(messageHash, v, r, s);
        require(recovered == signer && recovered != address(0), "sig");
        token.transfer(userWallet, amount);
    }

 contract SapienStakingPreview {
     OrderHash public immutable hasher;
 
+    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
+        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
+    bytes32 private constant STAKE_TYPEHASH = keccak256("Stake(address userWallet,uint256 amount,bytes32 orderId)");
+
     constructor(OrderHash _hasher) {
         hasher = _hasher;
     }
 
     function stakeDigest(address userWallet, uint256 amount, bytes32 orderId) external view returns (bytes32) {
-        return hasher.hashOrder(userWallet, amount, orderId);
+        bytes32 structHash = keccak256(abi.encode(STAKE_TYPEHASH, userWallet, amount, orderId));
+        bytes32 domainSeparator = keccak256(
+            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("SapienStaking"), keccak256("1"), block.chainid, address(this))
+        );
+        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
     }
 }
```

**Why it stops the exploit.** The baked signature is over `keccak256(abi.encodePacked(user, 1000e18, ORDER_1000_1))` = `0x1ab33d58…4eeb`. On the patched code `stakeDigest` returns an EIP-712 Stake hash that includes the `SapienStaking` domain, which is not that packed value, so `run()` reverts at `require(stakeDigest == rewardDigest, "same preimage")` before `claimReward`. Submitting the same stake signature to `claimReward` recovers against the RewardClaim digest and reverts `"sig"`. The signed user stays at 0 and the reward pool keeps 1,000 SAPIEN. A signature over the RewardClaim digest still pays 1,000.

**Provenance.** Quantstamp recommended EIP-712 typed structured data and tracking used orders. Sapien first moved both contracts to EIP-712 in `fa79159`, then in [4ba050c](https://github.com/Sapien-io/sapien-contracts/commit/4ba050c5db3fe00d6c39cad790a6d95834e2a624) used `RewardClaim` / `Stake` typehashes and per-contract domains. This PoC keeps `bytes32` order ids and has no unstake path, so the patch uses `RewardClaim(address userWallet,uint256 amount,bytes32 orderId)` and `Stake(address userWallet,uint256 amount,bytes32 orderId)` and omits staking `actionType` and `usedOrders`. Used-order tracking would not stop this attack: the stake signature is presented to `claimReward` for the first time. `OrderHashTyped` and `SapienRewardsFixed` are the PoC control and are unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/62036-signature-replay-attack-possible-between-stake-unstake-and-r.sol](patch/src/test/62036-signature-replay-attack-possible-between-stake-unstake-and-r.sol); [test/62036-signature-replay-attack-possible-between-stake-unstake-and-r_patch.sol](test/62036-signature-replay-attack-possible-between-stake-unstake-and-r_patch.sol) runs the same `Exploit` against it.

```bash
cd 62036-signature-replay-attack-possible-between-stake-unstake-and-r_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stake_signature_claims_rewards` (control, original code) | PASS: signed user holds 1,000 SAPIEN, reward pool holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `same preimage`; user holds 0, pool keeps 1,000; the stake signature on `claimReward` reverts `sig` |
| `test_patched_claimRewardStillPaysSignedReward` (functionality) | PASS: a RewardClaim signature pays 1,000; a Stake signature pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed hashing. "Go to the fix" stops on the EIP-712 Stake digest that `stakeDigest` now returns.

## How to reproduce

```bash
cd 62036-signature-replay-attack-possible-between-stake-unstake-and-r_exp
forge test -vv
```

test_exploit_stake_signature_claims_rewards asserts the signed user holds 1,000 and the pool holds 0. test_control_typed_hash_rejects_stake_signature asserts the typed hashes differ and the stake signature pays 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62036-signature-replay-attack-possible-between-stake-unstake-and-r.md
- Quantstamp Sapien report, June 2025: https://certificate.quantstamp.com/full/sapien/ffb7e698-6178-46f0-8df8-52e537af70c0/index.html
