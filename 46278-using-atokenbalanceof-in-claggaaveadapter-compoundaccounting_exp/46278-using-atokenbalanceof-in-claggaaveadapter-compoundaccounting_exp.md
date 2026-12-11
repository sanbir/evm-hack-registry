# Clave Clagg: an aToken donation inflates the vault and the next depositor mints 0 shares

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/arithmetic/precision-loss`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Victim's 10 tokens are absorbed; attacker ends with 110 tokens plus 1 wei |
| **Vulnerable contract** | `ClaggAaveAdapter._compoundAccounting` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | totalLiquidity is set from aToken.balanceOf |

## TL;DR

`_compoundAccounting` sets `totalLiquidity` to `aToken.balanceOf`. The attacker deposits 1 wei, donates 100 tokens, and compounds. The next 10 token deposit rounds to 0 shares. The attacker's 1 share then withdraws the donation and the victim's deposit. The attacker ends holding 110 tokens plus 1 wei. The victim holds 0 shares and 0 tokens.

## The vulnerable code

```solidity
function compound() external {
    poolInfo.totalLiquidity = token.balanceOf(address(this));
}
```

Share minting divides the deposit by `totalLiquidity / totalShares`. A direct aToken balance includes donations, so a 1 wei share can be priced above the next deposit.

## Root cause

Accounting uses the raw aToken balance. A donation changes the share price without minting shares.

## Preconditions

- The vault is empty.
- The attacker can donate aTokens to the vault and call compound.
- A later depositor adds 10 tokens.

## Attack walkthrough

1. The attacker deposits 1 wei and receives 1 share.
2. The attacker donates 100 tokens and compound sets total liquidity to the aToken balance.
3. The victim deposits 10 tokens and receives 0 shares.
4. The attacker withdraws. The victim's balance and share count are 0. The attacker holds 110 tokens plus 1 wei.

## Diagrams

```mermaid
flowchart TD
    A["Attacker deposits 1 wei for 1 share"] --> B["Donate 100 tokens and compound"]
    B --> C["totalLiquidity is the raw aToken balance"]
    C --> D["Victim deposits 10 tokens and mints 0 shares"]
    D --> E["Attacker withdraws 110 tokens plus 1 wei"]
```

## Impact

The first share can be inflated until later deposits mint nothing and can be withdrawn by the first depositor. This run takes the victim's 10 tokens on top of the donated 100, which the attacker supplied.

## Fix

**Mint 1e4 dead shares on the vault's first deposit.** The first `deposit()` now sets
`totalSupply` to 1e4 shares that nobody owns before it adds the depositor's shares. Nothing else
changes: `compound()` still reads the aToken balance, and the storage layout and interface are the
same. This is the fix Clave shipped (commit `cc4ff057`, verified by Cantina in the
[report](https://cdn.cantina.xyz/reports/cantina_clave_december2024.pdf)).

```diff
         if (poolInfo.totalSupply == 0) {
             shares = assets;
             poolInfo.totalLiquidity = assets;
+            poolInfo.totalSupply = 1e4; // FIX: 1e4 dead shares that nobody owns, minted on the first deposit
         } else {
             shares = assets * poolInfo.totalSupply / poolInfo.totalLiquidity;
             poolInfo.totalLiquidity += assets;
```

**Why it stops the exploit.** The attack needs the attacker's 1 wei share to be the whole supply,
so that a donation sets the price of one share above the next deposit. With the fix the 1 wei
deposit leaves `totalSupply` at 10001. The 100 aASSET donation and `compound()` still raise
`totalLiquidity` to 100e18+1, but one share is now worth about 0.01 aASSET. The victim's 10 aASSET
mints `10e18 * 10001 / (100e18+1) = 1000` shares, so the PoC's check `sharesOf(victim) == 0`
reverts with `victim shares` and nothing moves. Run without that check, the same steps return
0.009999 aASSET to the attacker's share; the rest of its 100 aASSET donation stays with the dead
shares. The victim withdraws 9.999 aASSET of its 10. Making a deposit round to 0 would now cost a
donation of about 10,000 times its size.

**Provenance.** Cantina recommended adding dead shares to `totalSupply` on the first deposit in
`ClaggBaseAdapter._depositAccounting()` (its sample uses 1e6). Clave fixed it in commit
`cc4ff057`. That repository is not public, so the commit's code could not be read. Cantina's
verification says 1e4 dead shares are now minted on the first deposit, and the patch applies that
to the PoC's `deposit()`. Cantina's alternative, accounting with the aToken scaled balance, was not
the shipped fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting.sol](patch/src/test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting.sol);
[test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting_patch.sol](test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_victim_deposit_mints_zero_shares` (control, original code) | PASS: victim has 0 shares and 0 tokens; attacker gains 10 aASSET |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim shares`; victim keeps 10 aASSET, attacker keeps 100 aASSET + 1 wei |
| `test_patched_donationLosesAndVictimKeepsValue` (attack steps without the PoC's checks) | PASS: victim mints 1000 shares and withdraws 9.999090991728024725 aASSET; attacker's share returns 0.009999090991728024 aASSET |
| `test_patched_depositWithdrawStillWork` (functionality) | PASS: 1:1 first deposit, proportional second deposit, both withdraw their deposit within 1e4 wei; only the dead shares remain |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the first deposit, where the dead
shares are added.

## How to reproduce

```bash
cd 46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_clave_december2024.pdf
