# Cook Finance Issuance — Caller-Chosen Weightings Drain CKToken Components via Thin Pancake Pools

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/logic/incorrect-state-transition · vuln/defi/flash-loan-attack

> **Reproduction:** the PoC compiles & runs offline in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source:
> [IssuanceModuleV2.sol](sources/IssuanceModuleV2_7Db3CB/IssuanceModuleV2.sol) and
> [CKToken.sol](sources/CKToken_A4e9f6/CKToken.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~2.82 BNB** net profit to the attacker (`2816924852223933205` wei), extracted from a Cook Finance CKToken's component inventory |
| **Vulnerable contract** | `IssuanceModuleV2` — [`0x7Db3CBAf736C049933A3Af28dBeD4A4442aa89d0`](https://bscscan.com/address/0x7db3cbaf736c049933a3af28dbed4a4442aa89d0#code) |
| **Victim CKToken** | [`0xA4e9f6032ee717710D8Fd3dCE0367d283e16f50e`](https://bscscan.com/address/0xa4e9f6032ee717710d8fd3dce0367d283e16f50e) |
| **Attacker EOA** | [`0xEe18c4c2E123402731f43d680e75ca2809c30f8b`](https://bscscan.com/address/0xee18c4c2e123402731f43d680e75ca2809c30f8b) |
| **Attacker contract** | [`0xeFFcB496CaE89E7E92abe17d22386345707CEEe4`](https://bscscan.com/address/0xeffcb496cae89e7e92abe17d22386345707ceee4) |
| **Attack tx** | [`0x51e46828b7aabfa810910b3f8ca535053716e6bcb8b7f94a4ff59757d71a1bca`](https://bscscan.com/tx/0x51e46828b7aabfa810910b3f8ca535053716e6bcb8b7f94a4ff59757d71a1bca) |
| **Chain / block / date** | BSC / 106,740,999 / June 2026 |
| **Bug class** | Permissionless `issueWithSingleToken2` accepts attacker-chosen component **weightings** that size swaps of the CKToken's own inventory through a **Pancake V2 spot adapter with zero min-out**, so thin-pool seeding turns a 1-unit issue into a real component drain |

---

## TL;DR

1. Cook's `IssuanceModuleV2.issueWithSingleToken2` ([IssuanceModuleV2.sol:3124-3153](sources/IssuanceModuleV2_7Db3CB/IssuanceModuleV2.sol#L3124-L3153)) lets anyone mint a CKToken by supplying a single component token and a **caller-chosen** `_weightings[]` array.

2. Internally `_issueWithSpec` ([IssuanceModuleV2.sol:3365-3387](sources/IssuanceModuleV2_7Db3CB/IssuanceModuleV2.sol#L3365-L3387)) does:
   ```solidity
   _issueTokenAmountToUse = _issueTokenQuantity.preciseMul(_weightings[i]).sub(1);
   componentReceived = _tradeAndWrapComponents(...); // zero min-out on Pancake spot
   ```
   There is **no bound** that weightings sum to 1e18, and no TWAP/oracle on the swap path.

3. The attacker seeds thin CAKE/component and vBNB/component Pancake V2 pools with ~0.02 BNB, then calls `issueWithSingleToken2` twice with weightings that force the CKToken to trade nearly its entire CAKE (then vBNB) inventory through those pools at manipulated prices.

4. After each issue, the attacker removes the seeded LP (recovering the drained components), swaps everything to BNB, and keeps the surplus.

5. Reproduced profit: **2.8369 BNB** ending balance / **2.8169 BNB** net over the 0.02 BNB seed (`assertGt(..., 2.7 ether)`), [output.txt](output.txt).

---

## The vulnerable code

```solidity
// IssuanceModuleV2.sol — issueWithSingleToken2 + _issueWithSpec
function issueWithSingleToken2(
    ICKToken _ckToken,
    address _issueToken,
    uint256 _issueTokenQuantity,
    uint256 _minCkTokenRec,
    address[] memory _midTokens,
    uint256[] memory _weightings,  // attacker-controlled "percentages"
    address _to,
    bool _returnDust
) external nonReentrant onlyValidAndInitializedCK(_ckToken) { ... }

// weightings size the CKToken-side trades with no sum/cap check and no min-out
uint256 _issueTokenAmountToUse = _issueTokenQuantity.preciseMul(_weightings[i]).sub(1);
componentReceived = _tradeAndWrapComponents(_ckToken, _issueToken, _issueTokenAmountToUse, ...);
```

**Root cause:** untrusted weightings + spot DEX adapter + zero minimum output = permissionless NAV/inventory extraction against any CKToken that holds real component balances.

---

## Attack flow

```mermaid
sequenceDiagram
  participant A as Attacker
  participant R as PancakeRouter
  participant M as IssuanceModuleV2
  participant CK as CKToken
  A->>R: seed thin CAKE/component pools (~0.02 BNB)
  A->>M: issueWithSingleToken2(CK, CAKE, 1, weightings*)
  M->>CK: trade components via manipulated pools
  A->>R: removeLiquidity (recover drained components)
  A->>M: issueWithSingleToken2(CK, vBNB, 1, weightings*)
  A->>R: removeLiquidity + swap all to BNB
  A->>A: ~2.82 BNB profit
```

---

## Recommendation

1. Cap and normalize weightings so they sum to exactly `1e18` (or use a fixed pro-rata schedule the issuer cannot override).
2. Require non-zero `minAmountOut` on every external swap, priced against a TWAP/oracle rather than spot.
3. Do not allow a single-token issue path to **sell** other components of the set — issue should only **buy** missing components up to the mint amount.
4. Add a max issue-size / max inventory-delta guard so one call cannot move nearly 100% of a component balance.

---

## Fix

**Cap the issue weightings at 100% of the deposited issue token.** `_issueWithSingleToken2` (the
shared body of `issueWithSingleToken2` and `issueWithEther2`) now calls a new internal pure helper,
`_validateWeightings`, which requires the caller's `_weightings` to sum to at most `1e18` (100%),
as the parameter's own NatSpec says they are "percentage in 18 decimals". Nothing else changes: no
storage, constructor, immutable or interface change.

```diff
         address[] memory components = _ckToken.getComponents();
         require(components.length == _weightings.length, "weightings mismatch");
         require(components.length == _midTokens.length, "midTokens mismatch");
+        _validateWeightings(_weightings);
         (uint256 maxCkTokenToIssue, uint256 returnedIssueToken) = _issueWithSpec(_ckToken, _issueToken, _issueTokenQuantity, _midTokens, _weightings, _returnDust);
         require(maxCkTokenToIssue >= _minCkTokenRec, "_minCkTokenRec not met");
         ...
         return (maxCkTokenToIssue, issueTokenToReturn);
     }
 
+    /**
+     * Weightings are percentages of the issue token in 18 decimals. Their sum must not exceed 100%,
+     * so the module never spends more of the issue token than the issuer deposited.
+     */
+    function _validateWeightings(uint256[] memory _weightings) internal pure {
+        uint256 totalWeighting = 0;
+        for (uint256 i = 0; i < _weightings.length; i++) {
+            totalWeighting = totalWeighting.add(_weightings[i]);
+        }
+        require(totalWeighting <= PreciseUnitMath.preciseUnit(), "weightings exceed 100%");
+    }
+
```

**Why it stops the exploit.** `_issueWithSpec` sizes each component's share as
`_issueTokenQuantity.preciseMul(_weightings[i]).sub(1)` and executes it from the CKToken's own
balances. The attacker deposits 1 wei of CAKE and sets the CAKE weighting to 99.9% of the
CKToken's CAKE balance times `1e18`, and every other weighting to `1,000,000e18`. Because the issue
token is itself a component, that CAKE share is counted as "received" without a trade, and
`_dustToReturn` hands everything above the tiny mint requirement back to the caller; the
`1,000,000e18` weightings only trade about `1e6` wei of CAKE into each other component through the
attacker's thin pools. The same is then repeated with vBNB. With the fix the weightings must add up to at most `1e18`, so the module can
spend at most the 1 wei that was deposited: the first `issueWithSingleToken2` call reverts with
`weightings exceed 100%`, the whole attack transaction unwinds, and the CKToken keeps its
371.7656 CAKE and 635.1762 vBNB (the attacker gains nothing).

**Provenance.** No Cook Finance post-mortem, fix commit or patched `IssuanceModuleV2` redeploy was
found (searched the web for the incident; the analysis linked below could not be fetched). The
patch is derived: it enforces the weightings' documented meaning and is item 1 of the
Recommendation above, in its "cap" form (sum at most 100% rather than exactly 100%, so an honest
issuer may still under-allocate and get the rest back). Items 2-4 (oracle-priced min-out, no
selling of other components, inventory-delta cap) are further hardening; they are not needed to
stop this attack, because once the module can only spend the issuer's own deposit, a bad price only
costs the issuer.

**Verified with Foundry.** The patched source ([patch/src/IssuanceModuleV2.sol](patch/src/IssuanceModuleV2.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.6.10), immutables carried
over, and etched over the live `IssuanceModuleV2` at the fork block
([patch/runtime/](patch/runtime/0x7db3cbaf736c049933a3af28dbed4a4442aa89d0.hex)).
[test/CookFinanceIssuance_patch.sol](test/CookFinanceIssuance_patch.sol) runs the same attack
contract against both versions:

```bash
_shared/run_poc.sh 2026-06-CookFinanceIssuance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsCkToken` (control, original code) | PASS: attacker nets 2.816924852223933205 BNB; CKToken CAKE 371.7656 → 0.3718, vBNB 635.1762 → 0.6352 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `weightings exceed 100%`; every CKToken component balance unchanged, attacker EOA ends with 0 BNB |
| `test_patched_honestIssueStillWorks` (functionality) | PASS: 50 CAKE with weightings summing to exactly 100% mints 1.2124 CKToken, returns 31.6042 CAKE as dust, and no component balance of the CKToken goes down |
| `test_patched_overweightedIssueRejected` (functionality) | PASS: a weighting of `1e18 + 1` is refused with `weightings exceed 100%` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" jumps to the new `require` in
`_validateWeightings`, where the first manipulated issue reverts.

---

## References

- Attack tx: https://bscscan.com/tx/0x51e46828b7aabfa810910b3f8ca535053716e6bcb8b7f94a4ff59757d71a1bca
- Analysis: https://x.com/DefimonAlerts/status/2071497001443770684
- Upstream PoC: DeFiHackLabs `src/test/2026-06/CookFinanceIssuance_exp.sol`
