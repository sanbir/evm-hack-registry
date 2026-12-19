# Fantium — mint can clear another user's allow-list permit

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dos/griefing

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo.md -->
<!-- date: 2023-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Fantium |
| **Finding** | MixBytes, January 2023, AuditVault 28051 |
| **Vulnerable code** | `FantiumMinterV1.mint` writes the allow list at `_to` |
| **Harm** | The victim's permit goes from 1 to 0. The attacker mints 1 NFT. The victim's mint reverts. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

While a collection is paused, a single allow-list permit can mint, and `mint` then sets that permit to false. The permit it reads and writes is `_to`, and `_to` is not required to be the caller. An intruder who is not on the list passes the victim, takes the paused mint, and the victim can no longer mint. Changing that permit normally needs `onlyPlatformManager`.

## The vulnerable code

The report points at the permit update after `FantiumMinterV1.sol` L266. L-12 describes the same path: the allow list is checked in `mint`, and a true entry allows one mint before it is set false.

```solidity
require(!paused || allowList[collectionId][_to], "not on allow list");
uint256 thisTokenId = collectionId * 1_000_000 + 1;
allowList[collectionId][_to] = false;
// @> VULN: _to was not checked, so this mint follows a cleared permit of someone else.
fantiumNFTContract.mintTo(msg.sender, thisTokenId);
```

## Root cause

The allow-list key is an argument, not `msg.sender`. The caller chooses whose one-mint permit is consumed. The NFT is then minted to the caller.

## Preconditions

The collection is paused. The victim's permit is true. The attacker's permit is false. The attacker pays the mint price, `100000000000000` wei.

## Attack walkthrough

1. `allowList[1][victim]` is true.
2. `allowList[1][attacker]` is false.
3. The attacker calls `mint(victim, 1)`.
4. The permit of `_to` is set to false, and `mintTo` runs for `msg.sender`.
5. The attacker holds 1 NFT.
6. The victim's balance is 0. Their own `mint` reverts because the permit is gone.

Control requires `_to == msg.sender`. The intruder's call reverts. The victim mints token 1000001 and owns it. The intruder's balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Victim permit is true and the attacker is not listed"] --> B["Attacker calls mint with _to equal to the victim"]
    B --> C["VULN: allowList of _to is set false"]
    C --> D["mintTo sends the NFT to msg.sender"]
    D --> E["Attacker balance is 1 and victim balance is 0"]
    E --> F["Victim mint reverts. Control mints token 1000001 to the victim"]
```

## Impact

The victim loses their only paused-collection mint. The permit goes from 1 to 0. The attacker, who was not allowed, holds 1 NFT. The victim's later mint reverts and their balance stays 0. With the sender check, the victim is the one who mints, and the intruder holds 0.

## Remediation

Do not let `mint` rewrite `allowList[_to]` unless `_to` is `msg.sender`, and do not treat an arbitrary `_to` as the allow-list subject. Permit changes that are not part of the caller's own mint should stay behind `onlyPlatformManager`.

## Fix

**Consume only the caller's allow-list permit.** `mint` requires `_to == msg.sender` before it does anything else, and the permit it reads and clears is `allowList[collectionId][msg.sender]`. The storage layout and the `mint(address,uint256)` arguments stay the same. `mintFixed` is unchanged.

```diff
     function mint(address _to, uint256 collectionId) external payable {
+        require(_to == msg.sender, "to");
         require(msg.value == PRICE, "price");
-        require(!paused || allowList[collectionId][_to], "not on allow list");
+        require(!paused || allowList[collectionId][msg.sender], "not on allow list");
         uint256 thisTokenId = collectionId * 1_000_000 + 1;
-        allowList[collectionId][_to] = false;
-        // @> VULN: _to was not checked, so this mint follows a cleared permit of someone else.
+        allowList[collectionId][msg.sender] = false;
         fantiumNFTContract.mintTo(msg.sender, thisTokenId);
     }
```

**Why it stops the exploit.** The attack calls `mint(victim, 1)` and pays `100000000000000` wei. `_to` is the victim and `msg.sender` is the attacker, so the new require reverts with `to` and the allow-list write never runs. After that revert `allowList[1][victim]` is still true and the attacker holds 0 NFTs. The victim's own mint then succeeds: they own token 1000001 and their balance is 1.

**Provenance.** MixBytes marks this finding Fixed in [commit fdb089fa](https://github.com/metaxu-art/fantium-smart-contracts/commit/fdb089fa02c36560645f5ae7a3ab06d63f37ee1f). The recommendation text is only "rethink the logic of `allowList`", and that repository no longer resolves. The shipped function is verified `FantiumV1.mint(uint256)` at [0x107cdE830181f13e70B979CC43C8Db1E23709AA4](https://polygonscan.com/address/0x107cdE830181f13e70B979CC43C8Db1E23709AA4#code) on Polygon: there is no `_to`, a paused collection requires and decrements `collectionIdToAllowList[id][msg.sender]`, and the token is minted to `msg.sender`. Allocation changes are `onlyRole(PLATFORM_MANAGER_ROLE)`. This patch applies that caller-scoped rule inside the synthetic `mint`. It keeps the boolean permit and the `_to` argument so the same attack calldata still reaches the guard, and it does not copy the later uint256 allocation counter.

**Verified with Foundry.** The patched copy is [patch/src/test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo.sol](patch/src/test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo.sol). [test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo_patch.sol](test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo_patch.sol) runs the same `Exploit` against it.

```bash
cd 28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_intruder_clears_another_users_permit` (control, original code) | PASS: victim permit 0, attacker holds 1 NFT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `to`; permit stays 1, attacker holds 0, then the victim mints token 1000001 |
| `test_patched_allowlistedCallerMints` (honest mint) | PASS: the caller owns token 1000001 and holds 1 NFT; a second mint reverts with `not on allow list` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `mint`. "Go to the fix" stops on `require(_to == msg.sender, "to")`, which reverts this call.

## How to reproduce

```bash
cd 28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Fantium/Fantium/README.md
- Audited file: `contracts/FantiumMinterV1.sol` at `cb2d97bc30c40321991fe5ab8fc798babba1610f` L266
