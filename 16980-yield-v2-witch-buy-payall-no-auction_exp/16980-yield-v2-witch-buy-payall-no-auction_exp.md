# Yield V2 Witch `buy`/`payAll` accepted vaults that were not under auction

> **Vulnerability classes:** vuln/logic/missing-check · vuln/defi/liquidation
>
> **Reproduction:** the test compiles and calls the historical Yield V2 `Witch` implementation, with only the Cauldron/Ladle/Join protocol boundary mocked. Both vulnerable entry points transfer the complete collateral balance while their auction records are empty.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16980-witchs-buy-and-payall-functions-allow-users-to-buy-collatera.md -->
<!-- date: 2021-06 -->

## Root cause

The audited `Witch` source at commit `698ff848^` (the parent of Yield Protocol's fix commit `698ff848`, “draft: minimal fix for require on buy and payAll”) reads `auctions[vaultId].start` to compute the price but never checks that the timestamp is non-zero. A caller can therefore invoke liquidation-only functions for a normal vault. The fix adds `require (auctions[vaultId].start > 0, "Vault not under auction")` to both functions.

The exact historical contract is vendored at [`src/vault/Witch.sol`](src/vault/Witch.sol). Its matching interface and utility sources are vendored under `src/vault/interfaces-package` and `src/vault/utils-v2`.

## Fix

**Make payAll revert unless the vault is under auction.** `Witch.payAll()` now checks
`activeAuction[id]` before it writes the vault or transfers any collateral; the placeholder
comment on that line becomes the check. Nothing else changes (storage layout, interface, the
excess computation and the transfer are as before). This is the check Yield Protocol shipped in
[vault-v2 commit `698ff848`](https://github.com/yieldprotocol/vault-v2/commit/698ff848ac817fc677e027e8edee346232a3718a),
which added `require (auctions[vaultId].start > 0, "Vault not under auction")` to both `buy` and
`payAll`.

```diff
         Vault storage vault = vaults[id];
         require(vault.owner != address(0), "unknown vault");
         uint256 excess = vault.collateralAmount - vault.debt;
-        // FIX: require(activeAuction[id], "auction inactive");
+        require(activeAuction[id], "Vault not under auction");
         vault.collateralAmount = vault.debt; // @> VULN: payAll liquidates collateral without an active auction.
         collateral.transfer(msg.sender, excess);
     }
```

**Why it stops the exploit.** The attack's key step is Bob calling `payAll` on Alice's 1,000
collateral / 400 debt vault, which nobody has put up for auction. The vulnerable code liquidated it
anyway and sent the 600 excess collateral to the caller. With the fix the call reverts with
`Vault not under auction` before the vault is touched: in the Playground run the whole `run()` is
rolled back and the attacker's collateral profit is 0 instead of 600; replayed step by step, the
vault still holds 1,000 collateral and 400 debt and Bob receives nothing. A vault that is under
auction is still liquidated exactly as before.

**Provenance.** Trail of Bits recommended that `buy` and `payAll` fail for a vault with no active
auction; Yield's commit `698ff848` ("draft: minimal fix for require on buy and payAll") did exactly
that by checking the auction's `start` timestamp. The same commit also switched `auction()` from
`cauldron.grab` to `cauldron.give`, which is unrelated to this finding and not adopted. The
Playground's single-file reduction models the auction record as the `activeAuction` flag and only
has `payAll`, so the patch adds the equivalent check there, with Yield's revert message. The
registry PoC test runs the vendored historical Witch in [`src/vault/Witch.sol`](src/vault/Witch.sol),
which stays unmodified.

**Verified with Foundry.** The patched Playground file and its test live next to the synthetic file
in the crypto.training repository: `scripts/poc-configs/synthetic/patched/16980-yield-v2-witch-buy-payall-no-auction/16980-yield-v2-witch-buy-payall-no-auction.sol` and
`scripts/poc-configs/synthetic/patched/16980-yield-v2-witch-buy-payall-no-auction/16980-yield-v2-witch-buy-payall-no-auction_patch.sol`. The diff above is the whole change
([`patch/fix.diff`](patch/fix.diff)). From the crypto.training repository root (it stages both files
into `test/`, runs this folder's suite and removes them again):

```bash
node scripts/run-site-patch-test.mjs 16980-yield-v2-witch-buy-payall-no-auction -vv
```

| Test | Result |
|---|---|
| `testPayAllCanDrainVaultWithoutAuction` (control, original vendored Witch) | PASS: `payAll` on a vault with `start == 0` exits all 1,000 collateral to the caller, vault left with 0 collateral and 0 debt |
| `testBuyCanDrainVaultWithoutAuction` (control, original vendored Witch) | PASS: `buy(400)` on the same vault exits all 1,000 collateral |
| `test_vulnerable_payAllDrainsInactiveVault` (control, unpatched Playground `payAll`) | PASS: with no auction, the caller receives 600 and the vault's collateral falls from 1,000 to 400 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Vault not under auction`; replayed step by step, the vault keeps 1,000 collateral and 400 debt, Bob receives 0 |
| `test_patched_payAllWorksDuringAuction` (functionality) | PASS: once the vault is under auction, `payAll` pays the liquidator 600 and leaves 400 collateral in the vault |
| `test_patched_unknownVaultStillRejected` (functionality) | PASS: a vault that does not exist still reverts with `unknown vault` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Witch. "Go to the fix" stops on the new `activeAuction` check in
`payAll`, where the call reverts.

## Reproduction

The fixture creates a 1,000-unit collateral / 400-unit debt vault with no auction entry, seeds the real Witch's collateral Join, and calls the real `payAll` and `buy` functions. Because `start` is zero, the historical implementation evaluates the final auction price and exits all 1,000 collateral to the caller.

```bash
cd 16980-yield-v2-witch-buy-payall-no-auction_exp
forge test -vvv
```

Expected result: `2 passed`. The assertions in [`test/16980-yield-v2-witch-buy-payall-no-auction_exp.sol`](test/16980-yield-v2-witch-buy-payall-no-auction_exp.sol) verify that the caller receives 1,000 collateral and that the vault's collateral and debt balances are reduced to zero.

## Sources

- [AuditVault finding #16980](https://github.com/Auditware/AuditVault/blob/main/findings/16980-witchs-buy-and-payall-functions-allow-users-to-buy-collatera.md)
- [Yield V2 vulnerable `Witch.sol` parent commit](https://github.com/yieldprotocol/vault-v2/tree/698ff848ac817fc677e027e8edee346232a3718a^/contracts)
- [Yield V2 fix commit `698ff848`](https://github.com/yieldprotocol/vault-v2/commit/698ff848ac817fc677e027e8edee346232a3718a)
