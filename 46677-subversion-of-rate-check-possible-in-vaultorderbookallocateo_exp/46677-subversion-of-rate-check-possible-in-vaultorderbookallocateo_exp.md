# Royco: a dummy campaign satisfies VaultOrderbook.allocateOrder

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The LP's 1,000 BASE is taken. The LP receives 0 of the REAL reward token the order requested |
| **Vulnerable contract** | `VaultOrderbook.allocateOrder` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the allocator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Campaign-loop index writes the rate onto `tokensRequested[i]` |

## TL;DR

`allocateOrder` adds `previewRateAfterDeposit(campaignIds[i])` into `tokenToRate[tokensRequested[i]]`. The index walks campaigns, not the LP's requested tokens. A permissionless dummy campaign with a rate of 1,000 is written onto the REAL key, the check `100 > 1000` does not revert, and the book pulls 1,000 BASE from the LP. The LP's REAL balance stays 0. Writing the rate onto `campaignToToken(campaignIds[i])` reverts the same fill.

## The vulnerable code

```solidity
uint256 rate = IVault(order.targetVault).previewRateAfterDeposit(campaignIds[i], quantity);
tokenToRate[order.tokensRequested[i]] += rate; // @> VULN: index i walks campaignIds but the cache key is tokensRequested[i]
```

```diff
- tokenToRate[order.tokensRequested[i]] += rate;
+ tokenToRate[IVault(order.targetVault).campaignToToken(campaignIds[i])] += rate;
```

## Root cause

There is no link between `campaignIds[i]` and `tokensRequested[i]`. The arrays can differ in length and in token. The later comparison reads the corrupted cache, so a worthless campaign satisfies a request for a real reward token.

## Preconditions

- An LP order requests REAL at rate 100 and has approved 1,000 BASE.
- The REAL campaign previews a rate of 0. A dummy campaign the caller controls previews 1,000.
- The caller passes `campaignIds = [dummy]` while `tokensRequested[0]` is still REAL.

## Attack walkthrough

1. The LP approves the book for 1,000 BASE.
2. The allocator calls `allocateOrder` with the dummy campaign id.
3. The dummy rate is added to `tokenToRate[REAL]`.
4. `100 > 1000` is false, so `OrderConditionsNotMet` does not fire.
5. `transferFrom` pulls the 1,000 BASE to the allocator.
6. The LP's REAL balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["LP order requests REAL at rate 100 and escrows 1000 BASE"] --> B["Allocator passes a dummy campaign whose preview rate is 1000"]
    B --> C["VULN adds that rate to tokenToRate of tokensRequested at the same index"]
    C --> D["The check compares 100 with 1000 and does not revert"]
    D --> E["1000 BASE moves from the LP to the allocator"]
    E --> F["The LP receives 0 REAL"]
```

## Impact

The LP loses 1,000 BASE. None of the requested REAL is delivered. The control, which credits the campaign's own token, reverts with `OrderConditionsNotMet` and leaves the deposit in the LP.

## Fix

**Credit each campaign's rate to the campaign's own reward token.** In `allocateOrder` the rate of
`campaignIds[i]` is now added to `tokenToRate[campaignToToken(campaignIds[i])]`, the token that
campaign actually pays, instead of to `tokenToRate[tokensRequested[i]]`. Nothing else changes:
same storage, same interface, same rate check. This is the fix Royco shipped
([commit f455475d](https://github.com/roycoprotocol/royco-iam/commit/f455475d32eb11cbddc090dd11d48a5f943dcad9),
"Assign to correct cache key").

```diff
         for (uint256 i = 0; i < campaignIds.length; ++i) {
             // Ensure that the LP could deposit quantity base tokens into the vault and still receive the desired reward rate,
             uint256 rate = IVault(order.targetVault).previewRateAfterDeposit(campaignIds[i], quantity);
-            tokenToRate[order.tokensRequested[i]] += rate; // @> VULN: index i walks campaignIds but the cache key is tokensRequested[i]
-            // FIX: tokenToRate[IVault(order.targetVault).campaignToToken(campaignIds[i])] += rate;
+            tokenToRate[IVault(order.targetVault).campaignToToken(campaignIds[i])] += rate; // FIX: credit the campaign's own reward token
+            // (was tokenToRate[order.tokensRequested[i]], keyed by the campaign loop index; Royco commit f455475d)
         }
```

**Why it stops the exploit.** The attack relies on the dummy campaign's rate of 1,000 landing on
the REAL key. With the fix the vault reports DUMMY as that campaign's token, so the 1,000 is
credited to `tokenToRate[DUMMY]`. `tokenToRate[REAL]` stays 0, the check `100 > 0` is true, and
`allocateOrder` reverts with `OrderConditionsNotMet` before `transferFrom`. The LP keeps its
1,000 BASE and the allocator receives nothing. Campaigns also no longer have to be passed in the
same order as `tokensRequested`.

**Provenance.** Cantina's recommendation (Kurt Barry) was this exact line, and Royco applied it
unchanged in commit f455475d. In this PoC `IVault.campaignToToken` already returns an `address`,
so the `address(...)` cast of the original is not needed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo.sol](patch/src/test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo.sol);
[test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo_patch.sol](test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dummy_campaign_takes_lp_deposit` (control, original code) | PASS: the allocator takes the LP's 1,000 BASE, the LP gets 0 REAL |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OrderConditionsNotMet`; with the deposit funded beforehand the LP keeps 1,000 BASE and its approval, the allocator gets 0, `tokenToRate[REAL]` stays 0 |
| `test_patched_honestFillStillWorks` (functionality) | PASS: a REAL campaign paying 150 fills a request for 100 REAL; 1,000 BASE move to the allocator |
| `test_patched_campaignOrderIndependent` (functionality) | PASS: two requested tokens filled with campaigns passed in reverse order; a REAL campaign paying 99 against a request for 100 still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed order book. "Go to the fix" stops on the line that now credits the
dummy rate to the dummy token.

## How to reproduce

```bash
cd 46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo_exp
forge test -vv
```

`test_exploit_dummy_campaign_takes_lp_deposit` asserts the allocator holds 1,000 BASE and the LP holds 0 REAL. `test_control_campaign_token_key_reverts` asserts the fixed cache key reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo.md
- Cantina Royco report, August 2024: https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf
- Royco fix commit cited by the finding: `f455475d`
