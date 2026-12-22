# A 3,000 deposit into a 0.60 redemption pool mints par shares and moves 750 to the old LP

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a.md -->
<!-- date: 2026-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Charlie's 3,000 deposit is worth 2,250. Alice withdraws 3,750, which is 750 more than her claim before the deposit |
| **Vulnerable contract** | `Redemption._iDeposit` |
| **Attacker EOA** | `0xda9a11165d441b5d3e3446d6b353d4fa9ca54599` (any new LP) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Shares are minted 1:1 with `stableValueNet` after the pool value has fallen below `totalSupply` |

## TL;DR

`iFetchShare` prices a user as `shares * poolValue / totalSupply`. `iDeposit` still does `shares += stableValueNet`. Alice deposits 5,000. Bob redeems 2,000, so the pool value is 3,000 and the supply is still 5,000. The rate is 0.60. Charlie deposits 3,000 and receives 3,000 shares. Those shares are worth 2,250. Alice's claim rises from 3,000 to 3,750, and she withdraws 3,750 USST. Minting `deposited * supply / poolValue` gives Charlie 5,000 shares and he withdraws his full 3,000.

## Background

Cyfrin's 17 June 2026 review of STBL ESS v2.0. The contest proof uses a 5,000 deposit against a 0.60 pool and shows about 1,333 moving to the old LP, with 1 wei of truncation. This run uses 3,000 so the same 0.60 rate divides evenly: the loss is 750 on both sides. The fix cited in the report is commit `32f6d32`, which mints `depositedValue * totalSupply / poolValue`.

## The vulnerable code

```solidity
} else {
    NFTID = yld.merge(NFTID, id);
    // @> VULN: shares are minted 1:1 with stableValueNet, ignoring pool value / totalSupply
    userData[msg.sender].stableValueNet += meta.stableValueNet;
    totalSupply += meta.stableValueNet;
}
```

The first deposit, when `NFTID` is 0, can mint 1:1. Every later deposit hits the branch above. `redeem` shrinks the pool NFT and does not reduce `totalSupply`, which is what drives the rate to 0.60.

## Root cause

`userData.stableValueNet` is a share count, because `iFetchShare` multiplies it by pool value and divides by supply. `iDeposit` treats it as an asset amount. After any redeem, pool value is below supply, so new shares are worth less than the assets just added. The difference is claimable by the shares already outstanding.

## Preconditions

- Alice has deposited 5,000 and holds 5,000 shares.
- A redeem of 2,000 has left pool value at 3,000 and supply at 5,000.
- Charlie deposits 3,000. No admin action is required.

## Attack walkthrough

1. Alice deposits 5,000. Supply and pool value are both 5,000.
2. Bob redeems 2,000. Pool value is 3,000. Supply is 5,000. Alice's claim is 3,000.
3. Charlie deposits 3,000. He is minted 3,000 shares, not `3000 * 5000 / 3000 = 5000`.
4. Pool value is 6,000 and supply is 8,000. Charlie's claim is `3000 * 6000 / 8000 = 2250`.
5. Alice's claim is `5000 * 6000 / 8000 = 3750`. She withdraws 3,750 USST.
6. Her gain over the pre-deposit claim is 750, which is Charlie's 3,000 minus 2,250.
7. The control mints Charlie 5,000 shares. His withdrawal is 3,000.

## Diagrams

```mermaid
flowchart TD
    A["Alice holds 5,000 shares against 5,000 of pool value"] --> B["A redeem of 2,000 leaves the pool at 0.60"]
    B --> C["Charlie deposits 3,000"]
    C --> D["VULN mints 3,000 shares instead of 5,000"]
    D --> E["Charlie can withdraw 2,250"]
    E --> F["Alice withdraws 3,750, which is 750 of Charlie's deposit"]
    C --> G["Control mints shares at value times supply over pool value"]
    G --> H["Control lets Charlie withdraw the full 3,000"]
```

## Impact

Charlie pays 3,000 and can take out 2,250. Alice, who does nothing after the deposit, withdraws 3,750 USST instead of the 3,000 her shares were worth before Charlie arrived. The 750 moves in the same transaction. Every later deposit while the pool is below peg does the same thing. The report's larger case, a 5,000 deposit at this same 0.60 rate, moves about 1,333.

## Remediation

When the pool NFT already exists, mint `stableValueNet * totalSupply / poolValue` and add that share count, not the raw deposit, to `userData` and `totalSupply`.

## Fix

**Mint deposit shares at the pool rate once the pool NFT exists.** In the branch that merges a
new NFT into the pool, `_iDeposit` now converts the deposit into shares at
`stableValueNet * totalSupply / poolValue`, reading the pool value before the merge, and credits
that share count to the user and to `totalSupply`. The first-deposit branch still mints 1:1.
Storage layout and the external interface are unchanged. This is the fix STBL shipped
([commit 32f6d32](https://github.com/USD-Pi-Protocol/stbl-contracts-evm-redemptions/commit/32f6d322a5fe3060ff8afd175d02bdcdc4592053)).

```diff
         } else {
+            uint256 shares = (meta.stableValueNet * totalSupply) / yld.getNFTData(NFTID).stableValueNet; // FIX: mint at the pool rate
             NFTID = yld.merge(NFTID, id);
-            // @> VULN: shares are minted 1:1 with stableValueNet, ignoring pool value / totalSupply
-            userData[msg.sender].stableValueNet += meta.stableValueNet;
-            totalSupply += meta.stableValueNet;
+            userData[msg.sender].stableValueNet += shares;
+            totalSupply += shares;
         }
```

**Why it stops the exploit.** The harm needs Charlie's 3,000 to buy only 3,000 shares in a pool
priced at 0.60. With the fix he gets `3000 * 5000 / 3000 = 5,000` shares. Supply becomes 10,000
against a pool value of 6,000, so Charlie's claim is his full 3,000 and Alice's stays at 3,000.
The PoC's `require(charlieClaim == 2250 ether, "charlie")` therefore reverts and the run is
rolled back. Alice is paid nothing out of Charlie's deposit.

**Provenance.** STBL fixed the finding in commit `32f6d32`. Cyfrin's verification says `iDeposit`
now mints `(depositedValue * totalSupply) / poolValue`, which is also the report's recommended
mitigation. The commit is not publicly readable, so the patch applies that change, as the
verification describes it, to this PoC's `_iDeposit`. The report's optional dead-shares
suggestion for the first deposit is not part of the patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a.sol](patch/src/test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a.sol);
[test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a_patch.sol](test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_charlie_loses_750_to_alice` (control, original code) | PASS: Charlie's claim 2,250, Alice gains 750 and withdraws 3,750 USST |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `charlie`; Alice is paid 0 |
| `test_patched_offPegDepositMintsAtPoolRate` (same sequence, step by step) | PASS: Charlie minted 5,000 shares, supply 10,000; Alice and Charlie each withdraw 3,000 |
| `test_patched_parDepositsAndWithdrawalsStillWork` (functionality) | PASS: at par a second deposit mints 1:1; Charlie withdraws 3,000, Alice 5,000, supply returns to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Redemption`. "Go to the fix" stops on the share calculation in
Charlie's deposit.

## How to reproduce

```bash
cd 66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a_exp
forge test -vv
```

`test_exploit_charlie_loses_750_to_alice` asserts Charlie's claim is 2,250, Alice's gain is 750, and Alice's USST balance is 3,750. `test_control_exchange_rate_mint_lets_charlie_withdraw_3000` asserts Charlie withdraws 3,000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-06-17-cyfrin-stbl-ess-v2.0.md
