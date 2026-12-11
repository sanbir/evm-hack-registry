# NFTMirror — Anyone can re-mint a token that was burned by the owner

> **Vulnerability classes:** access-roles · specific-token-type

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner_exp.sol](test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.md -->
<!-- date: 2024-12 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — burned shadow NFTs can be re-minted by anyone, breaking burn finality |
| **Protocol** | NFTMirror — `NFTShadow` |
| **Vulnerable code** | `burn()` unlocked branch does not re-lock; `_beforeTokenTransfer` only gates locked ids |
| **Bug class** | Missing state reset after burn / access control hole |
| **Finding** | Pashov Audit Group · NFTMirror-security-review 2024-12-30 · C-01 |
| **Report** | [pashov/audits NFTMirror](https://github.com/pashov/audits/blob/master/team/md/NFTMirror-security-review_2024-12-30.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.md) |
| **Status** | Audit finding. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Non-existent tokens default to **locked**, so only the beacon can mint them.
2. Owner can burn an **unlocked** token; burn does **not** set lock state back to locked.
3. After burn the id stays unlocked → anyone can call `mint(to, tokenId)` successfully.
4. Fix: `_setExtraData(tokenId, LOCKED)` after owner burn.

---

## The vulnerable code

```solidity
function burn(uint256 tokenId) external {
    if (tokenIsLocked(tokenId)) {
        _burn(tokenId);
    } else {
        // @> VULN: burn leaves the token unlocked — anyone can mint again
        _burn(msg.sender, tokenId);
        // FIX: _setExtraData(tokenId, LOCKED);
    }
}
```

```solidity
function _beforeTokenTransfer(...) internal view {
    if (msg.sender != BEACON_CONTRACT_ADDRESS) {
        if (tokenIsLocked(tokenId)) revert CallerNotBeacon();
    }
}
```

---

## Root cause

Mint gating relies on the default-locked status of token ids. Burn of an unlocked token clears ownership but leaves the unlock flag, so the gate no longer applies to the burned id.

---

## Preconditions

- Token was unlocked (beacon unlock path).
- Owner burns it.
- Attacker calls `mint` on the same id.

---

## Attack walkthrough

1. Beacon mints token `8903` to owner and unlocks it.
2. Owner burns `8903` → `tokenIsLocked(8903) == false` still.
3. Attacker mints `8903` to themselves → owns the "burned" id.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Beacon
    participant Shadow as NFTShadow
    participant Owner
    participant Attacker
    Beacon->>Shadow: mint + unlock
    Owner->>Shadow: burn unlocked token
    Note over Shadow: extraData stays UNLOCKED
    Attacker->>Shadow: mint same tokenId
    Shadow-->>Attacker: success — re-minted
```

---

## Impact

Burn is not final; arbitrary callers can resurrect burned shadow NFTs.

---

## Taxonomy

- `genome: access-roles`, `specific-token-type`
- `severity/high` · `sector/bridge` · Pashov Audit Group

---

## Fix

**Re-lock the token id when its owner burns an unlocked token.** The unlocked branch of `burn()`
gains one call, `_setExtraData(tokenId, LOCKED)`, after `_burn(msg.sender, tokenId)`. It takes the
line that held the PoC's `// FIX:` comment, so no other line moves. Nothing else changes: the
storage layout, the interface, the locked branch and `_beforeTokenTransfer` are as before.

```diff
             require(msg.sender == ownerOf[tokenId], "not owner");
             // @> VULN: burn leaves the token unlocked — anyone can mint(tokenId) again
             _burn(msg.sender, tokenId);
-            // FIX: _setExtraData(tokenId, LOCKED);
+            _setExtraData(tokenId, LOCKED); // FIX: re-lock the burned id so only the beacon can mint it again
         }
     }
```

**Why it stops the exploit.** The attack relies on the burned id 8903 keeping its unlocked flag,
so that `_beforeTokenTransfer` lets a non-beacon `mint` through. With the fix the burn puts 8903
back in the locked state every non-existent id has, and `tokenIsLocked(8903)` is `true` right after
the burn. The run's own check that the id stayed unlocked reverts with `should stay unlocked` and
the whole run is rolled back: the owner still holds 8903 and the attacker holds nothing. Replaying
the steps without that check, the owner's burn succeeds and the attacker's `mint(8903)` reverts
with `CallerNotBeacon`, so the burned token stays burned.

**Provenance.** Pashov Audit Group's recommendation for C-01: call `_setExtraData(tokenId, LOCKED)`
in `burn`'s `else` branch. The report names a fixes-review commit in the NFTMirror repository but
gives no per-finding fix status, and that repository is not public, so the code Yuga Labs shipped
could not be checked. The patch applies the recommendation as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.sol](patch/src/test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.sol);
[test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner_patch.sol](test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_burnAndRemint` (control, original code) | PASS: after the owner's burn the attacker re-mints 8903 and owns it; `tokenIsLocked(8903)` is `false` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `should stay unlocked`; the owner keeps 8903; step by step, `tokenIsLocked(8903)` is `true` after the burn and the attacker's re-mint reverts with `CallerNotBeacon` |
| `test_patched_ownerBurnAndBeaconRemintStillWork` (functionality) | PASS: beacon mint and unlock, owner burn of an unlocked token, beacon re-mint of the burned id; non-beacon mint of a fresh id and owner burn of a locked token still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `NFTShadow`. "Go to the fix" stops on the `_setExtraData(tokenId, LOCKED)`
call in `burn()`.

---

## Sources

- [AuditVault finding #50036](https://github.com/Auditware/AuditVault/blob/main/findings/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.md)
- [Pashov NFTMirror security review 2024-12-30](https://github.com/pashov/audits/blob/master/team/md/NFTMirror-security-review_2024-12-30.md)
