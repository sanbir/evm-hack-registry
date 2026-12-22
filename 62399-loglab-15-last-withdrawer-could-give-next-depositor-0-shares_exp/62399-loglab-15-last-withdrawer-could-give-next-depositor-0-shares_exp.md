# The last vault claim pays the request plus the idle balance

> **Vulnerability classes:** vuln/logic/last-withdraw · vuln/defi/overpayment

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A request of 100 is paid 150. The extra 50 is the vault's idle balance |
| **Vulnerable contract** | `Vault.claim` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The last claim sets `executedAssets` to `requestedAssets + idleAssets` |

```mermaid
flowchart TD
    A["The vault holds 150. The request is 100 and idle is 50"] --> B["This claim is the last one"]
    B --> C["VULN executed assets become 100 plus 50"]
    C --> D["The caller receives 150"]
    B --> E["Control pays the requested 100"]
    E --> F["50 stays in the vault"]
```

## TL;DR

`claim` treats the last withdrawal differently. When there is no shortfall it adds `idleAssets()` to the requested amount and transfers that sum. Idle assets are the balance that should stay for the next deposit.

The vault holds 150. The request is 100 and idle is 50. The last claim pays 150. The control pays 100 and leaves 50 in the vault.

## The vulnerable code

```solidity
uint256 idleAssets = idle;
assetsToClaim += idleAssets;
executedAssets = requested + idleAssets; // @> VULN: the last claim pays the request plus every idle asset
```

## Impact

The last withdrawer takes the idle balance on top of their request. Here that is 50 extra, and the vault is emptied.

## Fix

**Pay the last claim its request only, without sweeping idle assets.** In `Vault.claim` the
last-withdrawal branch no longer adds `idle` to the payout or to `assetsToClaim`; `executedAssets`
is the requested amount, as in the other branches. That is the only change: the storage layout
and the interface are as before.

```diff
             if (shortfall > 0) {
                 executedAssets = requested;
             } else {
-                uint256 idleAssets = idle;
-                assetsToClaim += idleAssets;
-                executedAssets = requested + idleAssets; // @> VULN: the last claim pays the request plus every idle asset
+                // FIX: idle assets are not swept to the last claimant. They stay in the
+                // vault, so assetsToClaim is not raised by them either.
+                executedAssets = requested; // FIX: the last claim is paid its request only
             }
         } else {
             executedAssets = requested;
```

**Why it stops the exploit.** The harm is the last claim taking the idle balance on top of its
request: 100 requested, 150 paid. With the fix the claim pays 100 and the 50 stays in the vault.
The run's check that it was paid 150 (`require(paid == 150 ether)`) reverts with `paid 150`, the
whole run is rolled back and no EXTRA-IDLE is marked. On the same state outside the exploit, the
claimant holds 100 and the vault keeps 50.

**Provenance.** Derived. The Hexens finding (LOGLAB-15) recommends reverting deposits that mint
zero shares or letting depositors set a minimum share amount; its Status is blank and no fix
commit is published. This model has no deposit function, so that recommendation has nothing to
attach to here. The patch removes the cause this PoC demonstrates, the last claim adding every
idle asset to the request, and matches the PoC's own `VaultFixed` control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares.sol](patch/src/test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares.sol);
[test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares_patch.sol](test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_last_claim_pays_idle` (control, original code) | PASS: the attacker holds 150, 50 EXTRA-IDLE marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid 150`; on the same state the claim pays 100 and 50 stays in the vault |
| `test_patched_lastClaimPaysTheRequest` (functionality) | PASS: the last claim pays the full 100 request, records 100 as executed and paid, `assetsToClaim` stays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the line that now pays the request only.

## How to reproduce

```bash
cd 62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares_exp
forge test -vv
```

`test_exploit_last_claim_pays_idle` asserts the caller receives 150. `test_control_pays_the_request_only` asserts a payment of 100 and 50 left in the vault.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares.md
- Hexens report: BasisOS, 2024-11-25
