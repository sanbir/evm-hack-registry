# Renzo bridge: xezETH supply desyncs from ezETH backing (H-06)

**Source:** Code4rena `2024-04-renzo`, commit `b5b5b76aeafd26c3607d1f0cda6835934d9e7b9e`
(`https://github.com/code-423n4/2024-04-renzo`).
**Vulnerable files:** `contracts/Bridge/L2/xRenzoDeposit.sol`,
`contracts/Bridge/L1/xRenzoBridge.sol`.

## Root cause

Minting xezETH is a two-step, two-chain flow and BOTH steps price the deposit at
the *current* ezETH valuation — sampled at two different times:

1. **L2** — `xRenzoDeposit.deposit()` mints `xezETH = amountOut * 1e18 / lastPrice`
   at the L2 valuation at deposit time.
2. **L1** — after `sweep()`, Connext calls `xRenzoBridge.xReceive()`, which deposits
   the bridged ETH into `RestakeManager.depositETH()`. That mints ezETH at the
   *L1* valuation via `RenzoOracle.calculateMintAmount(...)`, locks it in the
   `XERC20Lockbox`, mints an equal amount of xezETH and immediately **burns** it
   (an equivalent amount was already minted on L2).

`xReceive` never receives or reconciles the amount of xezETH the L2 actually
minted — it re-derives ezETH purely from the L1 valuation. When the ezETH price
rises between step 1 and step 3 (reward accrual, the normal case), the L1 mints
*fewer* ezETH than the xezETH already circulating on L2. Because
`XERC20Lockbox.withdraw()` always redeems xezETH → ezETH 1:1, the surplus xezETH
becomes permanently unbacked — akin to protocol bad debt.

## What the PoC deploys (all REAL audited source)

The real, unmodified `xRenzoDeposit`, `xRenzoBridge`, `XERC20` (xezETH) and
`XERC20Lockbox` are deployed. The L1 ezETH mint-rate uses the audited
`RenzoOracle.calculateMintAmount` formula verbatim inside a thin
`RestakeManagerStub` (the EigenLayer TVL plumbing that only *computes* TVL is
opaque restaking infra and is not part of this finding). The **only** mock is the
opaque cross-chain messenger (Connext), which carries none of the accounting.

## Exploit walkthrough (concrete numbers)

1. ezETH valuation starts at **1.0** (L1 TVL 100, supply 100).
2. Alice deposits **1 ETH** of WETH on L2 → mints **0.999000250000000000 xezETH**
   (1 ETH − 5 bps deposit fee − 5 bps router fee, ÷ price 1.0).
3. Rewards accrue: L1 valuation rises to **2.0** (TVL 200, supply 100).
4. `sweep()` → `xcall` → `xReceive` deposits the ~0.9995 ETH batch into Renzo,
   which mints only **0.499749999999999921 ezETH** at the 2.0 valuation. That
   ezETH is locked in the lockbox; a matching xezETH is minted and burned.
5. Result: **0.999000… xezETH in circulation** backed by only
   **0.499749… ezETH** in the lockbox.

**Harm:** Alice can redeem at most the backed half; attempting to redeem her full
balance 1:1 reverts (the lockbox is insolvent). She is left holding
**0.499250250000000079 xezETH** that is permanently unredeemable.

```mermaid
sequenceDiagram
    actor Alice
    participant L2 as xRenzoDeposit (L2)
    participant CX as Connext (messenger)
    participant BR as xRenzoBridge (L1)
    participant RM as RestakeManager
    participant LB as XERC20Lockbox
    Note over RM: ezETH valuation = 1.0
    Alice->>L2: deposit(1 ETH)
    L2-->>Alice: mint 0.999 xezETH  (price 1.0)
    Note over RM: rewards accrue -> valuation = 2.0
    Alice->>L2: sweep()
    L2->>CX: xcall(0.9995 nextWETH)
    CX->>BR: xReceive(0.9995 wETH)
    BR->>RM: depositETH(0.9995 ETH)
    RM-->>BR: mint 0.4997 ezETH  (price 2.0)
    BR->>LB: lock 0.4997 ezETH, mint+burn 0.4997 xezETH
    Note over Alice,LB: 0.999 xezETH circulating vs 0.4997 ezETH backing<br/>=> 0.4993 xezETH permanently unbacked
```

## Fix

**Send the L2-minted xezETH amount with each sweep and lock exactly that much ezETH on L1.** `xRenzoDeposit` records the xezETH it mints in a new `xezETHMintedSinceSweep` counter (appended after all existing storage) and `sweep()` sends it in the xcall data next to the collateral balance. `xRenzoBridge.xReceive` decodes that amount and mints exactly that much ezETH through a RestakeManager entry point, `depositETHForEzETH`, instead of `depositETH()`, which prices the bridged ETH at the current L1 valuation. Lockbox wrapping, the burn and the function signatures stay as they were.

```diff
         // Mint xezETH to the user
         IXERC20(address(xezETH)).mint(msg.sender, xezETHAmount);
+        // Record it: the next sweep tells the L1 exactly how much xezETH it must back
+        xezETHMintedSinceSweep += xezETHAmount;

-        // Need to send some calldata so it triggers xReceive on the target
-        bytes memory bridgeCallData = abi.encode(balance);
+        // Send the xezETH minted on this L2 for the swept batch, so the L1 backs it 1:1
+        bytes memory bridgeCallData = abi.encode(balance, xezETHMintedSinceSweep);
+        xezETHMintedSinceSweep = 0;

     receive() external payable {}
+
+    /// @dev xezETH minted on this L2 since the last sweep (appended after all existing storage)
+    uint256 public xezETHMintedSinceSweep;
 }

         uint32 _origin,
-        bytes memory
+        bytes memory _callData
     ) external nonReentrant returns (bytes memory) {

-        // Deposit it into Renzo RestakeManager
-        restakeManager.depositETH{ value: ethAmount }();
+        // The amount of xezETH the L2 already minted for this batch
+        (, uint256 xezETHMintedOnL2) = abi.decode(_callData, (uint256, uint256));
+
+        // Deposit it into Renzo RestakeManager, minting exactly the ezETH that backs the L2 xezETH
+        IRestakeManagerBridgeMint(address(restakeManager)).depositETHForEzETH{ value: ethAmount }(xezETHMintedOnL2);

         ezETH.mint(msg.sender, ezETHToMint);
     }
+    /// Bridge path: mint exactly the ezETH that backs xezETH already minted on an L2
+    /// (in Renzo this entry point must be restricted to the L1 bridge).
+    function depositETHForEzETH(uint256 _ezETHToMint) external payable {
+        totalTVL += msg.value;
+        ezETH.mint(msg.sender, _ezETHToMint);
+    }

+/// RestakeManager entry point the patched bridge uses to back L2-minted xezETH 1:1.
+interface IRestakeManagerBridgeMint {
+    function depositETHForEzETH(uint256 _ezETHToMint) external payable;
+}
```

**Why it stops the exploit.** The L2 still mints 0.999000250000000000 xezETH at its stale 1.0 price. On L1, which is at 2.0, `xReceive` used to mint only 0.499749999999999921 ezETH for the bridged 0.9995 ETH, so 0.499250250000000079 xezETH ended up with no ezETH behind it. With the patch the bridge mints and locks the full 0.999000250000000000 ezETH. The exploit redeems its whole xezETH balance 1:1, has 0 left over, and its own `require(stranded > 0, "no harm")` reverts. The price change between deposit and settlement now dilutes ezETH holders on L1 instead of leaving L2 xezETH without backing. The audit recommendation accepts this trade-off and leaves deposit/withdrawal queues to absorb it.

**Provenance.** This is the Code4rena recommendation for H-06 ([report](https://code4rena.com/reports/2024-04-renzo)): track the xezETH minted by `deposit()`, pass the amount in the `xcall`, and mint the equivalent ezETH in `xReceive()`. Renzo acknowledged the finding and shipped no code fix. They pointed to frequent price pushes and hourly sweeps, and H-06 is listed as out of scope of the 2024-06 mitigation review. The ezETH-minting entry point is added to the PoC's `RestakeManagerStub`, the stand-in for the real `RestakeManager`. Because the bridge now acts on the message payload, a production version also has to restrict `depositETHForEzETH` to the bridge and accept the amount only from the registered `xRenzoDeposit` over Connext's authenticated (slow) path (`_originSender`/`_origin`). The PoC's stub and mock messenger model neither. The patched copy also rewrites the file's twelve `../src/selected/…` imports to `../../../src/selected/…` so that it compiles from `patch/src/test/`; they resolve to the same source files.

**Verified with Foundry.** Patched source: [patch/src/test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent.sol](patch/src/test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent.sol); test: [test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_patch.sol](test/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_patch.sol).

```bash
cd 33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_xezETHSupplyDesyncsFromEzETHBacking` (control, original code) | PASS: 0.999000250000000000 xezETH circulating, 0.499749999999999921 ezETH backing, 0.499250250000000079 unbacked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no harm`; replaying the steps gives 0.999000250000000000 ezETH backing for 0.999000250000000000 xezETH, and the full balance redeems 1:1 |
| `test_patched_batchedDepositsStayFullyBacked` (functionality) | PASS: two deposits in one batch and a second batch are each backed 1:1, the bridged ETH reaches the L1 TVL, the counter resets on every sweep, and both users redeem everything |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the line in `xReceive` that mints exactly the L2-minted 0.999000250000000000 ezETH.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent_exp -vvvvv
```

Asserts: circulating xezETH `0.999000250000000000` > lockbox ezETH backing
`0.499749999999999921`; full-balance 1:1 redemption reverts; and
`0.499250250000000079` xezETH is left stranded and unredeemable.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33493-h-06-the-amount-of-xezeth-in-circulation-will-not-represent.md -->
