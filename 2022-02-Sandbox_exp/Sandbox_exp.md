# The Sandbox LAND Exploit — Public `_burn` of Anyone's NFT

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/access-control/broken-logic

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Land.sol](sources/Land_50f547/Land.sol).

---

## Key info

| | |
|---|---|
| **Loss** | Asset destruction / griefing (LAND NFTs of arbitrary users burned) |
| **Vulnerable contract** | `Land` — [`0x50f5474724e0Ee42D9a4e711ccFB275809Fd6d4a`](https://etherscan.io/address/0x50f5474724e0Ee42D9a4e711ccFB275809Fd6d4a#code) |
| **Victim** | `0x9cfA73B8d300Ec5Bf204e4de4A58e5ee6B7dC93C` (held 2,762 LAND in the PoC) |
| **Caller (attacker)** | `0x6FB0B915D0e10c3B2ae42a5DD879c3D995377A2C` |
| **Chain / block / date** | Ethereum mainnet / 14,163,041 / Feb 2022 |
| **Bug class** | Access control — the internal NFT `_burn` was exposed as an **external/public** function with no caller check, so anyone can burn any holder's tokens. |

---

## TL;DR

The Sandbox `Land` contract exposed what should have been an **internal** ERC721 helper as a **public**
function with no access control. `_burn(address from, address owner, uint256 tokenId)` was callable by
anyone, for any victim address, burning that victim's LAND NFT and decrementing their balance.

The PoC simply loops 100 times:

```solidity
cheats.startPrank(0x6FB0...A2C);                       // arbitrary caller — no special role
console.log("Before exploiting, victim owned NFT:", Land._numNFTPerAddress(victim)); // 2762
for (uint256 i = 0; i < 100; i++) {
    Land._burn(victim, victim, 3738);                  // ⚠️ burns victim's token #3738 each call
}
console.log("After exploiting, victim owned NFT:", Land._numNFTPerAddress(victim));  // 2662
```

The victim's NFT count drops from **2,762 → 2,662** (−100). Each `_burn(victim, victim, 3738)` emits
`Transfer(from=victim → 0x0, tokenId=3738)` and decrements the victim's `_numNFTPerAddress` storage
slot from 2,668 → 2,667 → … → 2,662 (visible in the trace's storage-change logs).

---

## Root cause

A **visibility / access-control defect**: an internal `_burn` (an ERC721 implementation detail) was
declared `public`/`external` instead of `internal`, with no `onlyOwner` / `onlyApprovedOperator` gate.

The correct ERC721 pattern is:
- `_burn` is **internal** (only the contract's own logic calls it).
- The public exit point is `burn(uint256 tokenId)`, which checks `_isApprovedOrOwner(msg.sender, tokenId)`.

Sandbox exposed the helper directly, so any address could destroy any other address's LAND. There was
no token-ownership or approval check tying the caller to the burned token.

---

## Preconditions

- None. Any externally-owned account or contract can call `Land._burn(victim, victim, tokenId)` for any
  victim that holds NFTs. The `tokenId` reused here (3738) happens to be re-minted/re-burnable under
  the contract's accounting; the core issue (no auth on `_burn`) is independent of token id.

---

## Diagrams

```mermaid
flowchart TD
    A(["Anyone calls Land._burn(victim, victim, 3738)"]) --> C["no access-control check (public/internal-flaw)"]
    C --> E["emit Transfer(victim → 0x0, 3738)<br/>_numNFTPerAddress[victim] -= 1"]
    E --> L["Loop 100× → victim loses 100 LAND"]

    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style L fill:#c8e6c9,stroke:#2e7d32
```

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker (arbitrary)
    participant L as Land
    participant V as Victim 0x9cfA…

    Note over V: holds 2,762 LAND
    loop 100×
        A->>L: _burn(victim, victim, 3738)
        L->>L: (no auth) Transfer(victim→0x0, 3738)#59; balance--
    end
    Note over V: now holds 2,662 LAND
```

---

## Remediation

1. **Make `_burn` `internal`** (or `private`) and never expose it publicly.
2. **Expose a single `burn(uint256)`** that enforces `_isApprovedOrOwner(msg.sender, tokenId)`.
3. **Add an access-control lint/test** that asserts no `public`/`external` function can move assets on
   behalf of a non-caller without an explicit approval check.
4. **Re-entrancy/CEI review** of all ERC721 helper functions to confirm visibility matches intent.

---

## Fix

**Make ERC721BaseToken._burn internal.** One word changes: `_burn(address from, address owner,
uint256 id)` is declared `internal` instead of `public`. Its body, the storage layout and every
other external function (`burn`, `burnFrom`, transfers, approvals) stay the same. This is the fix
The Sandbox shipped: commit
[`4239515`](https://github.com/thesandboxgame/sandbox-smart-contracts/commit/4239515728476cff55458b3ef53dfafc4a38fda0)
("fix: restricted visibility of _burn method"), deployed in the replacement LAND contract
[`0x5CC5B05a…0c38`](https://etherscan.io/address/0x5CC5B05a8A13E3fBDB0BB9FcCd98D38e50F90c38#code).

```diff
         return _operatorsForAll[owner][operator] || _superOperators[operator];
     }
 
-    function _burn(address from, address owner, uint256 id) public {
+    function _burn(address from, address owner, uint256 id) internal {
         require(from == owner, "not owner");
         _owners[id] = 2**160; // cannot mint it again
         _numNFTPerAddress[from]--;
```

**Why it stops the exploit.** The attack is a direct external call to `_burn(victim, victim, 3738)`.
With `_burn` internal, the compiler leaves its selector out of Land's function dispatcher, and Land
has no fallback, so every one of the 100 calls reverts with empty data before any storage is
touched. The helper can now only be reached through the two entry points that already checked the
caller: `burn(id)` burns the caller's own token (`from = msg.sender`, `owner = _ownerOf(id)`), and
`burnFrom(from, id)` requires the caller to be `from`, its operator, a super-operator or a
meta-transaction processor. On the original code the victim's LAND count drops 2,762 → 2,662 and
token 3738 is marked burned; on the patched code it stays at 2,762 and `_owners[3738]` is
unchanged. The attacker gains nothing in either run (this was griefing, not theft).

**Provenance.** The Sandbox's commit 4239515 (28 Dec 2021) makes exactly this change, in this
file. The fixed code went live in a new LAND contract on 28 Jan 2022 (the verified first
implementation behind the new proxy,
[`0x1fc6479b…06e0`](https://etherscan.io/address/0x1fc6479bdc7511c6803aff2f477e0fd3171606e0#code),
has the same solc 0.5.9 `ERC721BaseToken` with `_burn(...) internal`), and holders migrated their
LAND to it; the old contract the PoC forks stayed deployed. The patch applies the change verbatim
to the deployed Land's source. Item 2 of the Remediation above is already true of this contract:
the gated `burn(uint256)` and `burnFrom(address, uint256)` existed all along, and the only missing
piece was the helper's visibility.

**Verified with Foundry.** The patched source
([patch/src/src/Land/erc721/ERC721BaseToken.sol](patch/src/src/Land/erc721/ERC721BaseToken.sol)) is
compiled with the on-chain Land's settings (solc 0.5.9, optimizer 2000 runs) and etched over Land
at the PoC's fork block
([patch/runtime/](patch/runtime/0x50f5474724e0ee42d9a4e711ccfb275809fd6d4a.hex)).
[test/Sandbox_patch.sol](test/Sandbox_patch.sol) runs the PoC's 100 calls from the same caller
against both versions. The fork state only holds the slots the PoC touched, so the functionality
tests give an honest holder a 1x1 LAND by writing its owner word and balance directly.

```bash
_shared/run_poc.sh 2022-02-Sandbox_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_anyoneBurnsVictimLand` (control, original code) | PASS: victim LAND 2,762 → 2,662 after 100 `_burn` calls from an arbitrary address; token 3738 marked burned |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: all 100 calls revert with empty data; victim LAND 2,762 → 2,762; `_owners[3738]` unchanged |
| `test_patched_holderCanStillBurn` (functionality) | PASS: a stranger's `burnFrom` reverts "not authorized to burn"; the holder's own `burn` works (balance 1 → 0, token marked burned, `ownerOf` reverts "token does not exist") |
| `test_patched_approvedOperatorBurnFromAndTransfer` (functionality) | PASS: an operator approved for all burns with `burnFrom`; the holder's `transferFrom` to a buyer works |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same 100 calls against the fixed Land. "Go to the fix" stops in Land's function dispatcher
(`contract Land`), where the `_burn` call finds no matching function and reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-02-Sandbox_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 14,163,041). Infura mainnet in `foundry.toml`.
- Result: `[PASS] testExploit()` — victim LAND count `2762 → 2662` (100 burned).

---

*Reference: The Sandbox LAND `_burn` access-control flaw, Feb 2022.*
