# Fantium — mint delivers the NFT to the caller, not _to

> **Vulnerability classes:** vuln/access-control/missing-owner-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown.md -->
<!-- date: 2023-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Fantium |
| **Finding** | MixBytes, January 2023, AuditVault 28050 |
| **Vulnerable code** | `FantiumMinterV1.mint` mints to `msg.sender` |
| **Harm** | Token 1000000 is owned by the fan. The athlete passed as `_to` owns 0. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`mint(address _to, ...)` is documented as minting to `_to`. The final mint uses `msg.sender`. MixBytes paid `100000000000000` wei from the fan, passed the athlete, and `ownerOf(1000000)` printed the fan. The fix is `fantiumNFTContract.mintTo(_to, thisTokenId)`.

## The vulnerable code

`FantiumMinterV1.sol` L269. Token id is `collectionId * 1_000_000`, so collection 1 is token 1000000.

```solidity
function mint(address _to, uint256 collectionId) external payable {
    require(msg.value == PRICE, "price");
    require(_to != address(0), "to");
    uint256 thisTokenId = collectionId * 1_000_000;
    // @> VULN: the final mint is for msg.sender, not _to.
    fantiumNFTContract.mintTo(msg.sender, thisTokenId);
}
```

## Root cause

`_to` is checked only for the zero address. It is not the recipient of `mintTo`. Anyone who calls `mint` in order to give the token to another address keeps it.

## Preconditions

The caller pays the mint price, `100000000000000` wei. They pass a non-zero `_to` that is not themselves. Collection 1 has not minted token 1000000 yet.

## Attack walkthrough

1. The fan pays `100000000000000` wei.
2. `mint` is called with the athlete as `_to` and collection 1.
3. `mintTo` is called with `msg.sender` and token id 1000000.
4. The price is forwarded to the proceeds address.
5. `ownerOf(1000000)` is the fan.
6. The athlete's balance is 0.
7. The fan's balance is 1.

Control calls `mintTo(_to, thisTokenId)`. The athlete owns token 1000000. The caller owns 0.

## Diagrams

```mermaid
flowchart TD
    A["Fan pays the mint price and passes the athlete as _to"] --> B["mint builds token id 1000000"]
    B --> C["VULN: mintTo is called with msg.sender"]
    C --> D["ownerOf 1000000 is the fan"]
    D --> E["Athlete balance is 0"]
    E --> F["Control mintTo _to gives the athlete the token"]
```

## Impact

The address named as the owner receives 0 tokens. The caller receives token 1000000 after paying `100000000000000` wei. A mint that was addressed to the athlete does not arrive. The fixed call gives that token to the athlete and leaves the caller at 0.

## Remediation

Replace the recipient with `_to`: `fantiumNFTContract.mintTo(_to, thisTokenId)`.

## Fix

**Mint the token to `_to` instead of the caller.** `mint` now calls `fantiumNFTContract.mintTo(_to, thisTokenId)`. That is the only change: the storage layout, the external interface, the price check, and the payment to the proceeds address stay as they were. `mintFixed` is unchanged.

```diff
         require(msg.value == PRICE, "price");
         require(_to != address(0), "to");
         uint256 thisTokenId = collectionId * 1_000_000;
-        // @> VULN: the final mint is for msg.sender, not _to.
-        fantiumNFTContract.mintTo(msg.sender, thisTokenId);
+        // Mint to _to, the address named as the token's owner.
+        fantiumNFTContract.mintTo(_to, thisTokenId);
         (bool ok,) = PROCEEDS.call{value: msg.value}("");
         require(ok, "pay");
```

**Why it stops the exploit.** The fan pays `100000000000000` wei and passes the athlete as `_to` for collection 1. `mint` gives token 1000000 to the athlete, so `run()`'s check that the fan owns it reverts with `fan owns it`. The mint and the payment roll back: `ownerOf(1000000)` is the zero address, both balances are 0, and the proceeds address holds 0. The same `mint` on that minter, with the same price and the same `_to`, then leaves the athlete as `ownerOf(1000000)`, the fan at balance 0, and proceeds holding `100000000000000` wei.

**Provenance.** This is the change MixBytes recommended and recorded as fixed in [fdb089fa](https://github.com/metaxu-art/fantium-smart-contracts/commit/fdb089fa02c36560645f5ae7a3ab06d63f37ee1f) (`fantiumNFTContract.mintTo(_to, thisTokenId)`). That repository now returns 404, so the commit diff is not reachable; the patch is that one recipient change. The same re-audit commit also fixed an allowlist issue and collection-existence checks. Those are other findings. This model has no allowlist, and the patch does not add a caller denylist.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown.sol](patch/src/test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown.sol);
[test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown_patch.sol](test/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
cd 28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_mint_ignores_the_recipient` (control, original code) | PASS: fan balance 1, athlete balance 0, `ownerOf(1000000)` is the fan |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fan owns it`; after rollback both balances are 0 and proceeds is 0; the same mint then gives the athlete token 1000000, the fan stays at 0, and proceeds is `100000000000000` |
| `test_patched_mintDeliversToNamedOwner` (functionality) | PASS: the athlete owns 1000000, the caller owns 2000000, proceeds is `200000000000000`; a zero address, a short payment, and a second mint of token 1000000 revert and pay nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed minter. "Go to the fix" stops on `mintTo(_to, thisTokenId)`.

## How to reproduce

```bash
cd 28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/28050-undefined-behavior-for-mint-mixbytes-none-fantium-markdown.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Fantium/Fantium/README.md
- Audited file: `contracts/FantiumMinterV1.sol` at `cb2d97bc30c40321991fe5ab8fc798babba1610f` L269
