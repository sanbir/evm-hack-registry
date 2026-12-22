# Regnum Aurum: harvest books 0.1 yield on a 0.095 share position and takes 0.005 of principal

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The lending pool receives 0.1 asset. Fair yield is 0.095. Vault principal falls from 0.95 to 0.945 |
| **Vulnerable contract** | `VaultYield.harvest` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Yield is priced on assets deposited instead of shares minted |

## TL;DR

`_harvestYield` multiplies `totalDeposits` by the share-price increase. `totalDeposits` stores the 1e18 assets deposited, not the 0.95e18 shares received. A 0.1e18 price increase books 0.1e18 of yield. The shares earned 0.095e18. The extra 0.005e18 is depositor principal withdrawn to the lending pool.

## The vulnerable code

```solidity
uint256 priceDifference = currentSharePrice - lastSharePrice;
// @> VULN: totalDeposits is assets deposited, not the shares that earn the price
uint256 totalYield = (totalDeposits * priceDifference) / 1e18;
```

The finding's numbers: `1e18 * 0.1e18 / 1e18 = 0.1e18`, against `0.95e18 * 0.1e18 / 1e18 = 0.095e18`.

## Root cause

The deposit path records assets in `totalDeposits` and mints fewer shares. Harvest then treats that asset figure as if it were the share balance.

## Preconditions

- 1 asset deposited, 0.95 shares minted, `lastSharePrice` recorded as 1.
- Vault assets later stand at 1.045, so the share price is 1.1.

## Attack walkthrough

1. Read the share price. It is 1.1, so the difference from the recorded price is 0.1.
2. Harvest books `1 * 0.1 = 0.1` and transfers 0.1 to the lending pool.
3. Vault assets fall to 0.945. Principal at the old price was 0.95.
4. The control stores 0.95 in `totalDeposits`, books 0.095, and leaves 0.95 in the vault.

## Diagrams

```mermaid
flowchart TD
    A["1 asset deposited and 0.95 shares minted"] --> B["Share price rises by 0.1"]
    B --> C["VULN multiplies the 1 asset deposit by 0.1"]
    C --> D["Harvest withdraws 0.1 to the lending pool"]
    D --> E["Vault assets fall to 0.945"]
    B --> F["Share base of 0.95 books 0.095 and leaves 0.95"]
```

## Impact

Depositors' principal is 0.005 asset smaller, and `unclaimedRewards` is overstated by that amount. The lending pool's reserve is the account that received the extra withdrawal.

## Remediation

Store the minted shares in `totalDeposits`, which is what the finding recommends. Yield is then `shares * priceDifference / 1e18`.

## Fix

**Price the harvested yield on the vault's shares, not on the assets deposited.** One line of
`VaultYield.harvest()` changes: the price difference is multiplied by `shares`, the vault's share
balance, instead of `totalDeposits`. `totalDeposits` keeps recording assets. Storage layout and the
interface do not change.

```diff
         uint256 priceDifference = currentSharePrice - lastSharePrice;
-        // @> VULN: totalDeposits is assets deposited, not the shares that earn the price
-        uint256 totalYield = (totalDeposits * priceDifference) / 1e18;
+        // FIX: price the yield on the shares held, not on the assets deposited
+        uint256 totalYield = (shares * priceDifference) / 1e18;
         uint256 yieldToWithdraw = totalYield > assets ? assets : totalYield;
```

**Why it stops the exploit.** The share price still rises from 1.0 to 1.1, but the yield is now
`0.95e18 * 0.1e18 / 1e18 = 0.095e18`. Harvest sends 0.095 to the lending pool and leaves 0.95 in the
vault, exactly the principal at the old price. The PoC's own check `booked == 0.1 ether` fails with
`books 0.1 yield`, so `run()` reverts: nothing is booked and the vault keeps its 1.045 assets.

**Provenance.** The finding recommends storing shares in `vaultRewards.totalDeposits` and is marked
Resolved. Regnum Aurum's repository is private, so the fix commit is not linked. Pashov's next review
of the same contracts ([2025-08-12, commit d4f76fb](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md))
quotes the shipped `_harvestYield`. It multiplies the price difference by a separate share counter,
`vaultRewards.totalShares`, and keeps `totalDeposits` as the asset record. The patch applies that
shape. In this model the vault's share balance is the `shares` variable, so no new state is needed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.sol](patch/src/test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.sol);
[test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc_patch.sol](test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc_patch.sol)
runs the same `Exploit` against it.

```bash
cd 66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_harvest_books_principal` (control, original code) | PASS: books 0.1, fair 0.095, vault assets fall to 0.945 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `books 0.1 yield`; nothing booked, vault keeps 1.045, lending pool gets 0 |
| `test_patched_harvestBooksShareYield` (functionality) | PASS: harvest books 0.095, sends 0.095 to the pool, leaves 0.95; a second harvest books nothing |
| `test_patched_firstHarvestInitialisesPrice` (functionality) | PASS: the first harvest records the price and moves no funds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on line 79, where the yield is now
0.95 shares times 0.1.

## How to reproduce

```bash
cd 66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
- Reduced source: `test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.sol`
