# VaderPoolV2 `mintFungible` steals a victim's deposit to an attacker (arbitrary `from`)

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo.md -->

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/defi/frontrun · fake-account-substitution
>
> **Reproduction:** the test deploys the REAL, unmodified audited Vader dex-v2 contracts (`VaderPoolV2`, `BasePoolV2`, `SynthFactory`, `LPWrapper`, `LPToken`, `VaderMath`) vendored under `src/vader/` and runs the actual `mintFungible` + `burnFungible` exploit. Only the opaque native/foreign ERC20s are minimal real tokens.

<!-- date: 2021-11 -->

## Root cause

`VaderPoolV2.mintFungible` is `external` and permissionless, yet it takes a caller-supplied `from` and pulls BOTH deposits from it:

```solidity
function mintFungible(IERC20 foreignAsset, uint256 nativeDeposit, uint256 foreignDeposit, address from, address to)
    external override nonReentrant returns (uint256 liquidity)
{
    ...
    nativeAsset.safeTransferFrom(from, address(this), nativeDeposit);   // @> pulls from an ATTACKER-chosen address
    foreignAsset.safeTransferFrom(from, address(this), foreignDeposit); // @> pulls from an ATTACKER-chosen address
    ...
    lp.mint(to, liquidity);                                             // @> mints LP to an ATTACKER-chosen address
}
```

A user first `approve`s the pool for both assets, then calls `mintFungible` for themselves. Because `from` is unauthenticated, any account can front-run the victim, calling `mintFungible(foreignAsset, nativeDeposit, foreignDeposit, from = victim, to = attacker)`. The victim's approved native+foreign are pulled into the pool and the LP tokens are minted to the attacker — who then burns them to withdraw the victim's assets. The Vader team confirmed these mint functions should have carried `onlyRouter`. The fix is to remove `from` and transfer from `msg.sender`.

The exact audited source is vendored at [`src/vader/contracts/dex-v2/pool/VaderPoolV2.sol`](src/vader/contracts/dex-v2/pool/VaderPoolV2.sol) (`mintFungible`, L284-335).

## Exploit walkthrough (real numbers)

1. The victim holds 100 VADER + 100 USDC and `approve`s the pool for both (intending to add liquidity themselves).
2. The attacker calls `mintFungible(USDC, 100e18, 100e18, from = victim, to = attacker)`.
3. The victim's **100 VADER + 100 USDC** are pulled into the pool (first mint → `liquidity = nativeDeposit = 100e18`), and 100 LP is minted to the attacker.
4. The attacker `burnFungible`s the 100 LP and receives **100 VADER + 100 USDC** — the victim's entire deposit. The victim ends with 0 / 0.

```mermaid
sequenceDiagram
    participant V as Victim
    participant P as VaderPoolV2 (real)
    participant A as Attacker
    V->>P: approve(pool, max) for native + foreign
    A->>P: mintFungible(USDC, 100, 100, from=Victim, to=Attacker)
    P->>V: safeTransferFrom(Victim, pool, 100 VADER)
    P->>V: safeTransferFrom(Victim, pool, 100 USDC)
    P->>A: mint 100 LP
    A->>P: burnFungible(100 LP)
    P->>A: 100 VADER + 100 USDC
    Note over A: Attacker walks away with the victim's entire deposit
```

## Fix

**Pull mintFungible deposits from msg.sender, not a caller-supplied from.** `mintFungible` now `safeTransferFrom`s the native and foreign deposits from `msg.sender`. A caller who passes `from = victim` can no longer spend the victim's approvals. The `from` argument, the storage layout and the rest of the interface stay as they were.

```diff
-        nativeAsset.safeTransferFrom(from, address(this), nativeDeposit);
-        foreignAsset.safeTransferFrom(from, address(this), foreignDeposit);
+        nativeAsset.safeTransferFrom(msg.sender, address(this), nativeDeposit);
+        foreignAsset.safeTransferFrom(msg.sender, address(this), foreignDeposit);
         ...
-        emit Mint(from, to, nativeDeposit, foreignDeposit);
+        emit Mint(msg.sender, to, nativeDeposit, foreignDeposit);
```

**Why it stops the exploit.** The run still calls `mintFungible(USDC, 100e18, 100e18, from = victim, to = exploit)`. The patched pull spends the exploit's VADER. The exploit never approved the pool, so the token reverts with `ERC20: insufficient allowance`. The victim keeps 100 VADER and 100 USDC, and the exploit holds 0 of each. On the original code the same call drained both victim balances and the attacker recovered 100 of each.

**Provenance.** Code4rena H-14 recommended removing the `from` argument and transferring from `msg.sender` ([report](https://code4rena.com/reports/2021-11-vader)). Duplicate H-26 gave the same mitigation. Vader later added `onlyRouter` on `mintFungible` in [vader-protocol-v2 commit 42fb971](https://github.com/vetherasset/vader-protocol-v2/commit/42fb97108418766bbcbd3f51de613aa2445040cd); the matching router wrapper still forwarded a caller-supplied `from`. This PoC initializes the Exploit as the pool router, so `onlyRouter` would not stop the recorded attack. The patch keeps the `from` argument so the existing call still compiles, and pulls both deposits from `msg.sender` as H-14 recommended.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo.sol](patch/src/test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo.sol); [test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_patch.sol](test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_steals_victim_liquidity_via_arbitrary_from` (control, original code) | PASS: victim native and foreign both drop to 0; attacker recovers 100 of each |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ERC20: insufficient allowance`; victim still holds 100 VADER and 100 USDC; exploit holds 0 of each |
| `test_patched_honestMintAndBurnStillWork` (functionality) | PASS: an honest LP mints 100 LP from 100+100 and burns them back for 100 VADER and 100 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on line 1641, the native `safeTransferFrom` that now pulls from `msg.sender` and reverts.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_exp -vvvvv
```

Expected: `1 passed`. The assertions in [`test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_exp.sol`](test/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo_exp.sol) verify the victim's native and foreign both drop to 0 and the attacker recovers 100 of each.

## Sources

- [AuditVault finding #42336](https://github.com/Auditware/AuditVault/blob/main/findings/42336-h-14-anyone-can-arbitrarily-mint-fungible-tokens-in-vaderpoo.md)
- [code-423n4/2021-11-vader `VaderPoolV2.sol` (commit 607d2b9)](https://github.com/code-423n4/2021-11-vader/blob/607d2b9e253d59c782e921bfc2951184d3f65825/contracts/dex-v2/pool/VaderPoolV2.sol#L284-L335)
