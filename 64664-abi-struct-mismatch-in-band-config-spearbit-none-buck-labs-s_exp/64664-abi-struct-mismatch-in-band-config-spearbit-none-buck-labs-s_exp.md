# Buck Labs: The BandConfig struct mismatch makes LiquidityWindow ABI-decode floorBps from PolicyManage

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s.md -->

## Root cause

The BandConfig struct mismatch makes LiquidityWindow ABI-decode floorBps from PolicyManager's deviationThresholdBps (25 bps) instead of the real floorBps (100 bps), so requestRefund lets a refunder over-drain 7,500 USDC (75 bps of supply) of reserves below the intended floor to the attacker EOA.

```solidity

    address public policyManager;
    MiniToken public reserveToken;
    uint256 public totalTokenSupply;
    uint256 public reserves;

```

## Why it's exploitable here

The BandConfig struct mismatch makes LiquidityWindow ABI-decode floorBps from PolicyManager's deviationThresholdBps (25 bps) instead of the real floorBps (100 bps), so requestRefund lets a refunder over-drain 7,500 USDC (75 bps of supply) of reserves below the intended floor to the attacker EOA.

## Attack path

```mermaid
flowchart TD
  S0["Fetch band config from PolicyManager"]
  S1["Compute reserve floor from config"]
  S2["Fixed liquidity window contract"]
  S3["Supply base for floor collapse"]
  S4["Wire reserve token"]
  H["The BandConfig struct mismatch makes LiquidityWindow ABI-decode floorB"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L172** — Fetch band config from PolicyManager: Reads the current band's config from PolicyManager and ABI-decodes it into the local `BandConfig` struct.
2. **L173** — Compute reserve floor from config: Derives the reserve floor from the decoded config — the level refunds must not drain reserves below.
3. **L187** — Fixed liquidity window contract: Setup: the patched variant whose `BandConfig` layout matches PolicyManager, decoding the true 100-bps floor.
4. **L192** — Supply base for floor collapse: Root-cause bug: the mismatched `BandConfig` layout decodes `floorBps` from the 25-bps `deviationThresholdBps`, collapsing the reserve floor so refunds over-drain.
5. **L197** — Wire reserve token: Setup: constructor stores the reserve token that refunds are paid out of.
6. **L198** — Store total token supply: Setup: records the token supply the floor's basis-points are applied against.
7. **L202** — Floor calc reads BandConfig: Computes the floor from a `PolicyManager.BandConfig` — the exact struct whose field mismatch feeds the wrong `floorBps`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **The BandConfig struct mismatch makes LiquidityWindow ABI-decode floorBps from PolicyManager's deviationThresholdBps (25 bps) instead of the **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Read the reserve floor through a dedicated PolicyManager getter.** `PolicyManager` gets a
`getBandFloorBps(band)` view that returns the stored `floorBps`, and `LiquidityWindow` calls it
(in `requestRefund`, `readFloorBps` and `_calculateFloor`) instead of ABI-decoding
`getBandConfig` with its own mismatched `BandConfig` struct. Storage layout and the existing
functions are unchanged; the interface gains one function. This is the change Buck Labs shipped
in commit `5d79958`, as described in Spearbit's fix review
([Strong DAO / Buck Labs review, December 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Strong-DAO-Spearbit-Security-Review-December-2025.pdf)).

```diff
     function getBandConfig(uint8 band) external view returns (BandConfig memory) {
         return bands[band];
     }
+
+    function getBandFloorBps(uint8 band) external view returns (uint16) {
+        return bands[band].floorBps;
+    }
 }
@@
     function getBandConfig(uint8 band) external view returns (BandConfig memory);
+    function getBandFloorBps(uint8 band) external view returns (uint16);
 }
@@
-    function _calculateFloor(IPolicyManager.BandConfig memory bandConfig) internal view returns (uint256) {
-        // floorBps here is the MISREAD 5th field (deviationThresholdBps, 25 bps).
-        return (totalTokenSupply * bandConfig.floorBps) / BPS_DENOMINATOR;
+    function _calculateFloor(uint16 floorBps) internal view returns (uint256) {
+        // floorBps comes from PolicyManager's dedicated getter: no struct decode.
+        return (totalTokenSupply * floorBps) / BPS_DENOMINATOR;
     }
 
     /// @notice Exposes the floorBps value LiquidityWindow actually decodes.
     function readFloorBps(uint8 currentBand) external view returns (uint16) {
-        return IPolicyManager(policyManager).getBandConfig(currentBand).floorBps;
+        return IPolicyManager(policyManager).getBandFloorBps(currentBand);
     }
 
     function requestRefund(uint8 currentBand, uint256 amount, address to) external returns (uint256) {
-        IPolicyManager.BandConfig memory bandConfig =
-            IPolicyManager(policyManager).getBandConfig(currentBand); // decodes with the wrong layout
-        uint256 floor = _calculateFloor(bandConfig);
+        uint16 floorBps =
+            IPolicyManager(policyManager).getBandFloorBps(currentBand); // dedicated floor getter
+        uint256 floor = _calculateFloor(floorBps);
         require(reserves - amount >= floor, "below reserve floor");
```

**Why it stops the exploit.** The attack relies on `LiquidityWindow` reading word 4 of
`PolicyManager.BandConfig` (`deviationThresholdBps`, 25 bps) as its `floorBps`, which puts the
floor at 2,500 USDC and lets a 7,500 USDC refund through. With the getter, no struct is decoded:
the window gets the real `floorBps` of 100, the floor is 1,000,000 USDC x 100 / 10,000 = 10,000
USDC (the whole reserve), and the same 7,500 USDC refund reverts with `below reserve floor`. The
exploit's `run()` reverts there: the attacker receives 0 and the window keeps its 10,000 USDC.

**Provenance.** Spearbit recommended either sharing `PolicyManager`'s `BandConfig` definition or
adding a dedicated floor getter; Buck Labs chose the getter (commit `5d79958`, verified by
Spearbit). That commit is not in a public repository we could find, so the patch reproduces the
change as the fix review describes it, on this PoC's contracts. The now unused local
`IPolicyManager.BandConfig` struct is left in place, and the PoC's `LiquidityWindowFixed`
negative control is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s.sol](patch/src/test/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s.sol);
[test/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s_patch.sol](test/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_abiStructMismatch_drainsReservesBelowFloor` (control, original code) | PASS: floor misread as 25 bps; 7,500 USDC refunded to the attacker, reserves down to 2,500 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `below reserve floor`; window reads 100 bps, attacker gets 0, reserves stay at 10,000 USDC |
| `test_patched_refundsAboveFloorStillWork` (functionality) | PASS: from 30,000 USDC a 5,000 USDC refund pays out, refunding down to exactly the 10,000 USDC floor works, one more unit reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `getBandFloorBps` call in
`requestRefund`, just before the refund reverts.
