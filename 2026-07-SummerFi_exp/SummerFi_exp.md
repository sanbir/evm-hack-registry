# Summer.fi FleetCommander — NAV Inflation via Empty-Ark Donation of Undervalued vgUSDC

> **Vulnerability classes:** vuln/defi/donation-attack · vuln/oracle/price-manipulation · vuln/defi/flash-loan-attack

> **Reproduction:** offline Foundry project at [this folder](.). Trace: [output.txt](output.txt).
> Sources: [FleetCommander](sources/FleetCommander_98C49e/), [SiloManagedVaultArk](sources/SiloManagedVaultArk_61d706/),
> [SiloVault / vgUSDC](sources/SiloVault_8399C8/).

---

## Key info

| | |
|---|---|
| **Loss** | **~5.60M DAI** reproduced on FleetA (`5597682112787981084159961` wei); full incident ~6.02M incl. FleetB |
| **Vulnerable contract** | FleetCommander A — [`0x98C49e13bf99D7CAd8069faa2A370933EC9EcF17`](https://etherscan.io/address/0x98c49e13bf99d7cad8069faa2a370933ec9ecf17#code) |
| **Empty ark** | SiloManagedVaultArk — [`0x61d7063041d83C8ca3E42c39181dFd14B3Bc76c2`](https://etherscan.io/address/0x61d7063041d83c8ca3e42c39181dfd14b3bc76c2) |
| **Undervalued vault** | Silo vgUSDC — [`0x8399C8Fc273bD165C346Af74A02e65f10e4FD78F`](https://etherscan.io/address/0x8399c8fc273bd165c346af74a02e65f10e4fd78f) (counts depegged xUSD at par) |
| **Attacker** | [`0x7BF716167B48CF527725722C6d79494b45B3BDCa`](https://etherscan.io/address/0x7bf716167b48cf527725722c6d79494b45b3bdca) |
| **Attack contract** | [`0x0514F827C129C16418a0933E03C99A6AF982FC61`](https://etherscan.io/address/0x0514f827c129c16418a0933e03c99a6af982fc61) |
| **Attack tx** | [`0x0db528c44f23fc7fa4544684a2fab81096450a14aae8bc89f42cd0592d43da12`](https://etherscan.io/tx/0x0db528c44f23fc7fa4544684a2fab81096450a14aae8bc89f42cd0592d43da12) |
| **Chain / block** | Ethereum / 25,471,347 / July 2026 |
| **Bug class** | Fleet NAV = live sum of ark `totalAssets()` with **no manipulation guard**; donating cheap vgUSDC into an **empty** ark inflates share price for a dominant depositor who then redeems against other LPs |

---

## TL;DR

1. Summer.fi Lazy Summer `FleetCommander` prices shares from the **sum of each ark's `totalAssets()`** with no smoothing, donation resistance, or empty-ark gate.

2. One FleetA ark was a SiloManagedVault pointing at Silo **vgUSDC**, which still valued depegged Stream **xUSD** collateral near par. That made vgUSDC mintable far below the value the fleet would later attribute to it.

3. Attack (Morpho flash USDT + USDC):
   - Force liquidity out of Morpho-backed VaultV2 arks (`forceDeallocate`) so the later redeem can be served.
   - Mint cheap vgUSDC: USDT → xUSD (Uniswap V4) → vgUSDC (Balancer V3).
   - Deposit a **dominant** FleetA position at honest NAV (~64.8M USDC path).
   - **Donate** the cheap vgUSDC into the empty SiloManagedVault ark → Fleet NAV jumps.
   - Redeem inflated shares → drain other LPs' USDC.
   - Convert surplus USDC → DAI via Curve 3pool; repay Morpho.

4. Reproduced profit: **5,597,682.11 DAI** ([output.txt](output.txt)); PoC asserts `> 5_000_000e18`. Remaining ~0.4M of the public 6.02M figure came from a second fleet leg not in this PoC.

---

## Root cause

```text
Fleet share price ∝ Σ ark.totalAssets()
empty ark accepts raw vgUSDC donation → totalAssets jumps
no max deposit / no virtual offset / no same-block NAV freeze
attacker holds majority shares minted pre-donation → redeems post-donation at inflated price
```

Compounded by vgUSDC treating depegged xUSD as full-value collateral (oracle/asset-quality failure in the Silo vault).

---

## Attack flow

```mermaid
sequenceDiagram
  participant A as Attacker
  participant M as Morpho
  participant V4 as Uniswap V4
  participant Bal as Balancer V3
  participant F as FleetCommander A
  participant Ark as Empty Silo Ark
  A->>M: flash USDT + USDC
  A->>V4: USDT → xUSD
  A->>Bal: xUSD → cheap vgUSDC
  A->>F: deposit large USDC (honest NAV)
  A->>Ark: donate vgUSDC
  Note over F: NAV inflated
  A->>F: redeem majority shares
  A->>A: USDC→DAI, repay Morpho
```

---

## Recommendation

1. Ignore empty arks (or require governance activation) until they have verified strategy deposits.
2. Use manipulation-resistant NAV (internal accounting, not raw token balances in arks).
3. Same-block / same-tx deposit+redeem guards; max share of supply per deposit.
4. Ensure underlying vaults (vgUSDC) do not value depegged collateral at par.

---

## Fix

**Count only the vault shares the ark deposited itself.** `SiloManagedVaultArk` keeps its own
`boardedShares` count, raised by the shares `_board()` receives from `vault.deposit()` and
lowered by the shares `_disembark()` burns, and values only those in `totalAssets()` and
`_withdrawableTotalAssets()` instead of `vault.balanceOf(address(this))`. Nothing else changes:
one `uint256` is appended after the inherited `ArkConfig` struct (slot 10, zero at the fork block
because the ark was empty), with no new immutable, constructor change or interface change.

```diff
     ISiloVault public immutable vault;
+    /// @notice Vault shares this Ark obtained by depositing (`_board`). Shares transferred
+    ///         in from outside are not counted, so a donation cannot move totalAssets().
+    uint256 private boardedShares;
@@
     function totalAssets() public view override returns (uint256 assets) {
-        uint256 shares = vault.balanceOf(address(this));
+        uint256 shares = boardedShares;
         if (shares > 0) {
             assets = vault.convertToAssets(shares);
         }
@@
-        uint256 shares = vault.balanceOf(address(this));
+        uint256 shares = boardedShares;
         if (shares > 0) {
             withdrawableAssets = vault.maxWithdraw(address(this));
+            uint256 boardedAssets = vault.convertToAssets(shares);
+            if (withdrawableAssets > boardedAssets) {
+                withdrawableAssets = boardedAssets;
+            }
         }
@@
     function _board(uint256 amount, bytes calldata) internal override {
         config.asset.forceApprove(address(vault), amount);
-        vault.deposit(amount, address(this));
+        boardedShares += vault.deposit(amount, address(this));
     }
@@
     function _disembark(uint256 amount, bytes calldata) internal override {
         if (amount == totalAssets()) {
             vault.redeem(
-                vault.balanceOf(address(this)),
+                boardedShares,
                 address(this),
                 address(this)
             );
+            boardedShares = 0;
         } else {
-            vault.withdraw(amount, address(this), address(this));
+            boardedShares -= vault.withdraw(amount, address(this), address(this));
         }
     }
```

**Why it stops the exploit.** The attack needs the ark to value vgUSDC that was simply
transferred into it: in the vulnerable run the empty ark jumps to 7,121,248.91 USDC after the
donation, and redeeming the attacker's 60,787,157.49 FleetA shares (bought for 64,828,534.99 USDC)
pays out 70,959,584.38 USDC. With the fix the ark never deposited anything, so `boardedShares` is
0 and its `totalAssets()` stays 0 after the donation. The share price does not move, the same
redeem pays 64,828,534.99 USDC (the deposit minus 1 wei), and the attacker cannot repay the
65,419,171.88 USDC Morpho flash loan: the transaction reverts with `transferFrom reverted`.
FleetA keeps its 9,680,827.97 USDC of assets and the attacker gets no DAI.

**Provenance.** Derived. No public post-mortem with a code fix was found. Summer.fi's own
repository shows an operational response instead: Safe batches that sweep and remove arks and
fleet wind-down proposals ([fleet cleanup commit](https://github.com/OasisDEX/summer-earn-protocol/commit/76d94514c6)),
plus a tracker for the stolen funds; `SiloManagedVaultArk.sol` was not changed after the exploit.
The patch removes the cause named above for the in-scope contract (the ark pricing the fleet's
position from its raw vgUSDC balance). It goes further than "ignore empty arks" (Recommendation 1):
a donation into an ark that does hold a position is ignored too. The second cause, Silo vgUSDC
valuing depegged xUSD near par, lives in a third-party vault and is not patched here.

**Verified with Foundry.** The patched source
([patch/src/src/contracts/arks/SiloManagedVaultArk.sol](patch/src/src/contracts/arks/SiloManagedVaultArk.sol))
is compiled with the on-chain ark's exact compiler settings (0.8.28, via-IR, 50 runs), immutables
carried over, and etched over the ark at the fork block
([patch/runtime/](patch/runtime/0x61d7063041d83c8ca3e42c39181dfd14b3bc76c2.hex)).
[test/SummerFi_patch.sol](test/SummerFi_patch.sol) runs the PoC's `Exploiter` against both versions:

```bash
_shared/run_poc.sh 2026-07-SummerFi_exp --match-path test/SummerFi_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsFleet` (control, original code) | PASS: attacker gains 5,597,682.11 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `transferFrom reverted`; attacker gains 0 DAI, FleetA `totalAssets()` and share supply unchanged (9,680,827.97 USDC) |
| `test_patched_donationDoesNotMoveNav` | PASS: vgUSDC sent to the ark stays there, but the ark reports 0 and FleetA's NAV and share price do not change |
| `test_patched_boardedPositionStillCounted` | PASS: shares the ark holds through `boardedShares` are still valued (3,473,889.39 USDC for half the attacker's vgUSDC); a further donation is ignored |
| `test_patched_honestDepositAndRedeem` | PASS: a 100,000 USDC FleetA deposit redeems back 99,999.999999 USDC |

The offline fork state does not hold the Silo vault's supply-cap config, so `vgUSDC.deposit()`
reverts (`AllCapsReached`) and a real `board()` cannot run here; the boarded-position test puts
the position in place directly (vgUSDC moved into the ark plus the matching `boardedShares`).

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed ark. "Go to the fix" opens `totalAssets()` at the moment
`maxRedeem()` prices FleetA's shares after the donation, where the ark now reports 0.

---

## References

- Attack tx: https://etherscan.io/tx/0x0db528c44f23fc7fa4544684a2fab81096450a14aae8bc89f42cd0592d43da12
- Upstream PoC notes in `test/SummerFi_exp.sol`
