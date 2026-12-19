# DYAD: `updateXP` can be omitted during liquidation

> **Vulnerability classes:** vuln/logic · vuln/accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — `VaultManagerV5.liquidate` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles (real ERC20/collateral accounting and the verbatim audited `DyadXPv2` math); local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md -->

## Root cause

`VaultManagerV5.liquidate` calls `dyad.burn(id, msg.sender, amount)`, which changes the note's debt. A note's `DyadXPv2` XP accrues with a debt bonus that grows with `dyadMinted`, so the XP snapshot must be resynced with `dyadXP.updateXP(id)` whenever the debt changes. But `updateXP` is only called inside the collateral loop, guarded by `if (address(vault) == KEROSENE_VAULT)`. Kerosene lives in a separate bounded vault set, so the general `vaults[id]` set iterated here holds only non-kerosene collateral (wETH, etc.); the branch never matches, `updateXP` is skipped, and `noteData[id].dyadMinted` keeps the pre-liquidation (higher) debt. The vulnerable code, reproduced verbatim:

```solidity
    function liquidate(uint256 id, uint256 to, uint256 amount)
        external
        isValidDNft(id)
        isValidDNft(to)
        returns (address[] memory, uint256[] memory)
    {
        uint256 cr = collatRatio(id);
        if (cr >= MIN_COLLAT_RATIO) revert CrTooHigh();
        uint256 debt = dyad.mintedDyad(id);
        dyad.burn(id, msg.sender, amount); // changes `debt` and `cr`

        lastDeposit[to] = block.number; // `move` acts like a deposit

        uint256 numberOfVaults = vaults[id].length();
        address[] memory vaultAddresses = new address[](numberOfVaults);
        uint256[] memory vaultAmounts = new uint256[](numberOfVaults);

        uint256 totalValue = getTotalValue(id);
        if (totalValue == 0) return (vaultAddresses, vaultAmounts);

        for (uint256 i = 0; i < numberOfVaults; i++) {
            Vault vault = Vault(vaults[id].at(i));
            vaultAddresses[i] = address(vault);
            if (vaultLicenser.isLicensed(address(vault))) {
                uint256 depositAmount = vault.id2asset(id);
                if (depositAmount == 0) continue;
                uint256 value = vault.getUsdValue(id);
                uint256 asset;
                if (cr < LIQUIDATION_REWARD + 1e18 && debt != amount) {
                    uint256 cappedCr = cr < 1e18 ? 1e18 : cr;
                    uint256 liquidationEquityShare = (cappedCr - 1e18).mulWadDown(LIQUIDATION_REWARD);
                    uint256 liquidationAssetShare = (liquidationEquityShare + 1e18).divWadDown(cappedCr);
                    uint256 allAsset = depositAmount.mulWadUp(liquidationAssetShare);
                    asset = allAsset.mulWadDown(amount).divWadDown(debt);
                } else {
                    uint256 share = value.divWadDown(totalValue);
                    uint256 amountShare = share.mulWadUp(amount);
                    uint256 reward_rate = amount.divWadDown(debt).mulWadDown(LIQUIDATION_REWARD);
                    uint256 valueToMove = amountShare + amountShare.mulWadUp(reward_rate);
                    uint256 cappedValue = valueToMove > value ? value : valueToMove;
                    asset = cappedValue * (10 ** (vault.oracle().decimals() + vault.asset().decimals()))
                        / vault.assetPrice() / 1e18;
                }
                vaultAmounts[i] = asset;

                vault.move(id, to, asset);
@>              if (address(vault) == KEROSENE_VAULT) { // updateXP runs ONLY here; a non-kerosene seizure leaves noteData[id].dyadMinted stale after dyad.burn changed the debt
                    dyadXP.updateXP(id);
                    dyadXP.updateXP(to);
                }
            }
        }

        emit Liquidate(id, msg.sender, to, amount);

        return (vaultAddresses, vaultAmounts);
    }
```

## Why it's exploitable here

Following the finding's scenario with a note holding 1000e18 kerosene (the XP driver), 1 wETH ($2000) collateral, and 1600e18 DYAD debt:

1. Collateral ratio is `2000e18 / 1600e18 = 1.25e18`, below the 150% `MIN_COLLAT_RATIO`, so the note is liquidatable.
2. A liquidator burns 800e18 of debt (`dyad.burn`) and the loop seizes the wETH collateral via `vault.move`.
3. Because the seized vault is wETH, not `KEROSENE_VAULT`, `updateXP(id)` is skipped. On-chain `dyad.mintedDyad(id)` is now the correct 800e18, but `DyadXPv2`'s stored `dyadMinted` stays the stale 1600e18.
4. XP accrues with `bonus = deposited + deposited * dyadMinted / (dyadMinted + deposited)`. The stale note computes its bonus on 1600e18 (`~1615e18`) instead of the true 800e18 (`~1444e18`) — roughly 12% more XP every second, forever.
5. That excess XP — XP the note should never have earned — dilutes every honest staker's share of kerosene rewards. The PoC quantifies it against an identical, correctly-resynced reference note and marks the over-accrual at a sink.

## Attack path

```mermaid
flowchart TD
  S0["Ceil helper sizes the seizure"]
  S1["Only non-kerosene collateral registered"]
  S2["Seed the note's DYAD debt"]
  S3["Confirm the note is liquidatable"]
  S4["Load the note's only vault"]
  H["updateXP skipped — note keeps inflated XP, honest stakers diluted"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xd3760b84…`:

1. **L66** — Ceil helper sizes the seizure: Setup: the mulWadUp ceil helper backs the liquidation math that sizes how much wETH collateral gets moved out of the note.
2. **L117** — Only non-kerosene collateral registered: Setup: adding the wETH vault stores it as the sole entry in vaults[id], a non-kerosene set the KEROSENE_VAULT branch never matches.
3. **L443** — Seed the note's DYAD debt: Setup: debt bookkeeping routed through the manager seeds the note's minted DYAD, the value that drives its XP debt-bonus.
4. **L460** — Confirm the note is liquidatable: collatRatio reads the note's minted DYAD debt; with debt 1600e18 against $2000 collateral the ratio is 1.25e18, under the 150% minimum.
5. **L487** — Load the note's only vault: The liquidate loop loads the note's only collateral vault, the non-kerosene wETH vault, after dyad.burn already halved the debt.
6. **L503** — Compute the seized wETH amount: The branch computes the reward rate and the amount of wETH to move from the liquidated note to the liquidator.
7. **L512** — updateXP gated to kerosene branch: Root cause: updateXP runs only when the seized vault is KEROSENE_VAULT, so this wETH seizure skips it and leaves noteData[id].dyadMinted stale.
8. **L521** — Liquidation returns without XP resync: liquidate returns after burning half the debt without resyncing XP, so the note keeps accruing XP on the stale 1600e18 debt bonus forever.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: after a partial liquidation seizes wETH collateral, `dyad.mintedDyad(id)` drops to 800e18 while `DyadXPv2`'s snapshot stays at 1600e18, so the liquidated note over-accrues XP versus an identical correctly-resynced note — the excess minted to the sink as the quantified integrity loss. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Resync a note's XP as soon as liquidation burns its debt.** `liquidate` calls `dyadXP.updateXP(id)` immediately after `dyad.burn`, the same call `burnDyad` and `mintDyad` already make when debt changes. The snapshot is written before the `totalValue == 0` return and before the vault loop. The storage layout and the external interface stay as they are. The kerosene branch still refreshes both notes after a kerosene transfer.

```diff
         uint256 debt = dyad.mintedDyad(id);
         dyad.burn(id, msg.sender, amount); // changes `debt` and `cr`
+        dyadXP.updateXP(id); // debt changed: resync this note even if no kerosene vault is seized

         lastDeposit[to] = block.number; // `move` acts like a deposit
```

```diff
                 vault.move(id, to, asset);
-                if (address(vault) == KEROSENE_VAULT) { // @> VULN: updateXP only runs for the KEROSENE_VAULT branch; a non-kerosene seizure leaves noteData[id].dyadMinted stale after dyad.burn changed the debt
+                if (address(vault) == KEROSENE_VAULT) { // kerosene moved: refresh both notes after the transfer
                     dyadXP.updateXP(id);
                     dyadXP.updateXP(to);
```

**Why it stops the exploit.** The same run burns 800e18 of a 1600e18 debt and `vault.move` still transfers 0.44e18 wETH. `updateXP(id)` has already stored `dyadMinted = 800e18`. `run()` requires that snapshot to still equal 1600e18, so it reverts with `expected stale snapshot debt` and the sink's XP-LOSS balance stays 0. On the original code that run mints `147692307692307692160000000000000` XP-LOSS to the sink. An honest liquidation of the same position leaves the snapshot at 800e18, moves 0.44e18 wETH, and after one day `balanceOfNote` equals the reference note (`1247999999999999999616000000000000`). A note with no collateral, where `totalValue == 0` returns before the loop, still ends with debt 0 and a snapshot of 0.

**Provenance.** Pashov H-03 recommends updating the liquidated note's XP after the debt changes ([Dyad security review](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md)). In the audited [`VaultManagerV5`](https://github.com/DyadStablecoin/contracts/blob/973cb961198890449e0a80b4be4065dccff0abc0/src/core/VaultManagerV5.sol) (`973cb96`), `burnDyad` and `mintDyad` already call `dyadXP.updateXP(id)` after the debt change; `liquidate` calls `dyad.burn` directly and resyncs only inside `if (address(vault) == KEROSENE_VAULT)`. The fixes-review commit [`fe10994`](https://github.com/DyadStablecoin/contracts/blob/fe10994f7ba9477ca464c5ec286f99eaea1dc18c/src/core/VaultManagerV5.sol) still has that shape. Current `main` replaces `DyadXPv2` with [`DyadXP`](https://github.com/DyadStablecoin/contracts/blob/main/src/staking/DyadXP.sol), whose `NoteXPData` drops `dyadMinted` and accrues `elapsed * keroseneDeposited`. [`liquidate` on main](https://github.com/DyadStablecoin/contracts/blob/main/src/core/VaultManagerV5.sol) calls `beforeKeroseneWithdrawn` and `afterKeroseneDeposited`. Copying that struct would change this PoC's storage layout, so the debt-bonus formula stays and the omission is closed by the `burnDyad` call. M-03's `beforeKeroseneWithdrawn` edit is a separate finding; this seizure is wETH, and the kerosene branch remains so a kerosene move still refreshes both notes after the transfer.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit.sol](patch/src/test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit.sol);
[test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit_patch.sol](test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_updateXPOmitted_staleDebtOverAccruesXP` (control, original code) | PASS: snapshot 1600e18, debt 800e18, excess `147692307692307692160000000000000` XP-LOSS at the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `expected stale snapshot debt`; sink XP-LOSS 0; debt, collateral and snapshot rolled back to 0 |
| `test_patched_liquidationResyncsDebtAndSeizesWeth` (functionality) | PASS: snapshot 800e18, 0.44e18 wETH seized, one-day `balanceOfNote` `1247999999999999999616000000000000` equals the reference; a no-collateral liquidation ends at debt 0 and snapshot 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed manager. "Go to the fix" stops on `dyadXP.updateXP(id)` immediately after `dyad.burn`.
