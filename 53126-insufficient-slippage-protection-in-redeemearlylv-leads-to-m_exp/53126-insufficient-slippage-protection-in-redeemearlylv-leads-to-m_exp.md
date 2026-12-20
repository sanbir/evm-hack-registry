# Cork — Insufficient slippage protection in `redeemEarlyLv` leads to MEV via flash swaps

> **Vulnerability classes:** impact/mev/frontrun · fot-slippage · spot-price

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/53126-…_exp.sol](test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.md -->
<!-- date: 2024-12 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `platform/cantina` · `severity/high` · genome: `spot-price` · `frontrun` · `fot-slippage`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — early LV redemption only floors RA; CT/DS/PA can be skewed by AMM manipulation while RA min still passes |
| **Protocol** | Cork Protocol — `VaultCore.redeemEarlyLv` |
| **Vulnerable code** | Only `result.raReceivedFromAmm < amountOutMin` is checked |
| **Bug class** | Incomplete multi-asset slippage protection |
| **Finding** | Cantina — Cork, December 2024 · #53126 · reporter **Sujith Somraaj** |
| **Report** | [cantina_competition_cork_december2024.pdf](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.md) |
| **Fix** | Cork PR 280 — add min-out params for CT/DS/PA |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `redeemEarlyLv` takes `amountOutMin` and checks it **only** against RA from the AMM.
2. CT / DS / PA received have no floors.
3. Attacker skews the RA/CT pool (e.g. flash-style RA→CT swap) so the redeem still clears the RA min but CT is worse.
4. User's basket is value-extracted on the unprotected legs.

## Diagrams

```mermaid
sequenceDiagram
  participant A as Attacker
  participant P as RA/CT AMM
  participant U as User
  participant V as VaultCore
  A->>P: Skew pool RA-heavy CT-light
  U->>V: redeemEarlyLv amountOutMin=RA_floor
  V->>P: removeLiquidity
  P-->>V: more RA, less CT
  V->>V: RA min passes#59; CT unchecked
  V-->>U: unfavorable basket
```

## Impact

MEV extraction from early LV redeemers; incomplete slippage surface on multi-asset exit.

## Fix

**Floor CT and DS on redeemEarlyLv, not only RA.** `RedeemEarlyParams` gains `ctAmountOutMin`,
`dsAmountOutMin` and `paAmountOutMin`. After the existing RA check, `redeemEarlyLv` reverts
`InsufficientOutputAmount` when CT or DS is below the caller's floor. Storage layout is unchanged
(the vault only holds immutables). This is the fix Cork shipped
([commit 70d4d02](https://github.com/Cork-Technology/Depeg-swap/commit/70d4d0253d476c34fea3377e67911cf05aa3de7b)
in [PR 280](https://github.com/Cork-Technology/Depeg-swap/pull/280)).

```diff
     uint256 amountOutMin; // protects RA
+    uint256 ctAmountOutMin;
+    uint256 dsAmountOutMin;
+    uint256 paAmountOutMin;
 ...
         if (result.raReceivedFromAmm < redeemParams.amountOutMin) {
             revert("InsufficientOutputAmount");
         }
+        if (result.ctReceivedFromAmm < redeemParams.ctAmountOutMin) {
+            revert("InsufficientOutputAmount");
+        }
+        if (result.dsReceived < redeemParams.dsAmountOutMin) {
+            revert("InsufficientOutputAmount");
+        }
```

**Why it stops the exploit.** The attacker still swaps 50 RA into the 100/100 pool, leaving
150 RA and 66.666666666666666667 CT. The user's 1% withdrawal then returns 1.5 RA and
0.666666666666666666 CT. The RA floor of 1 RA still passes. The patched call also carries a
1 CT floor, so `ctReceivedFromAmm < ctAmountOutMin` reverts with `InsufficientOutputAmount`.
The LV burn and the AMM withdrawal roll back: the user keeps 1 LV and receives neither RA nor CT.
An unskewed redeem with the same 1 RA / 1 CT / 1 DS floors still pays 1 RA + 1 CT.

**Provenance.** Cantina finding 53126 recommended these min-out parameters; the report marks
the issue Fixed in PR 280. Cork added the three fields and the CT/DS/PA checks in commit
70d4d02. The live check sums `ctReceivedFromAmm + ctReceivedFromVault` and also floors PA.
This reduction has no vault-held CT and no PA leg, so the patch checks CT from the AMM and DS,
and keeps `paAmountOutMin` on the struct unused. The PoC user previously could only pass an RA
floor; the patched `User.redeem` forwards the fair CT and DS floors so the recorded run uses
the new checks.

**Verified with Foundry.** The patched copy is
[patch/src/test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.sol](patch/src/test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.sol).
[test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m_patch.sol](test/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m_patch.sol)
runs the same `Exploit` against it.

```bash
cd 53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: skewed redeem pays 1.5 RA and 0.666666666666666666 CT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsufficientOutputAmount`; user keeps 1 LV, RA and CT stay 0 |
| `test_patched_unskewedRedeemPaysFairBasket` (honest redeem) | PASS: unskewed redeem pays 1 RA + 1 CT and burns the 1 LV |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the CT floor check, where
0.666666666666666666 CT is below the 1 CT minimum.

## Sources

- [AuditVault #53126](https://github.com/Auditware/AuditVault/blob/main/findings/53126-insufficient-slippage-protection-in-redeemearlylv-leads-to-m.md)
- [Cantina Cork Dec 2024](https://cdn.cantina.xyz/reports/cantina_competition_cork_december2024.pdf)
- Reduced `redeemEarlyLv` RA-only check from the finding (Cork PR 280 fixed)
