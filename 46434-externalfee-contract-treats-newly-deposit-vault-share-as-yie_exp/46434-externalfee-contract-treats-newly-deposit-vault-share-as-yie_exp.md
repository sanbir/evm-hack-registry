# Balmy: a direct vault-share deposit is charged a performance fee

> **Vulnerability classes:** `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5,000 of a 100,000 share deposit is skimmed before any yield |
| **Vulnerable contract** | `ExternalFeeStrategy._fees_deposited` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2024-11 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Deposit included in the performance-fee snapshot |

## TL;DR

The user transfers ERC-4626 shares straight to the strategy, then the strategy is told about the deposit. `_fees_deposited` reads `balanceOf` after that transfer, compares it with a zero `lastBalance`, and charges the 500 bps performance fee on the deposit itself. The user is credited 95,000. The fee recipient receives 5,000.

## Background

Cantina review of Balmy, November 2024, reported by Blockdev. The report's assumption is an empty strategy and a 500 bps performance fee. Depositing the underlying asset snapshots a zero share balance. Depositing the share token itself does not.

## The vulnerable code

```solidity
uint256 currentBalance = shares.balanceOf(address(this)); // deposit already included
uint256 performanceFee = _calculateFees(currentBalance, performanceFeeBps); // @> VULN: deposit counted as yield
```

The fix is to snapshot before the user's transfer, or to stop sending shares directly to the strategy. Balmy described that change across PR 77 and PR 133.

## Root cause

The fee baseline is updated only inside `_fees_deposited`, but the tokens are already on the contract when that function reads the balance. The whole deposit looks like yield.

## Preconditions

- Performance fee is 500 bps and the strategy share balance starts at 0.
- The user deposits the vault share token, not the underlying asset.
- No reward has been paid into the strategy.

## Attack walkthrough

1. The user approves and deposits 100,000 shares.
2. `transferFrom` delivers them before the fee math.
3. `currentBalance` is 100,000.
4. The fee is `(100,000 - 0) * 500 / 10,000 = 5,000`.
5. Those 5,000 shares are transferred to the fee recipient.
6. The credited amount is 95,000.

## Diagrams

```mermaid
flowchart TD
    A["User holds 100,000 vault shares"] --> B["Shares are transferred straight to the strategy"]
    B --> C["balanceOf is already 100,000"]
    C --> D["VULN fee uses that balance as yield"]
    D --> E["5,000 shares move to the fee recipient"]
    E --> F["User is credited 95,000"]
```

## Impact

The depositor loses 5 percent of the deposit on the same call that delivers it. The fee recipient's share balance increases by 5,000 ether units. An underlying deposit on an empty strategy, which snapshots before shares exist, credits the full 100,000 and charges 0.

## Remediation

Do not count shares that just arrived as yield. Snapshot the balance before the transfer, or pull the tokens only after the strategy has recorded the baseline.

## Fix

**Pull the deposited shares only after the fee snapshot.** `depositShares()` no longer receives
the shares before the fee logic runs. `_fees_deposited()` reads the strategy's balance first and
then pulls the user's shares through a new internal `_connector_deposit()` helper, on both the fee
and the zero-fee path. Storage layout and the external interface are unchanged. This is the order
Balmy shipped: the strategy now pulls the tokens itself in its connector deposit step
([earn-core PR 77](https://github.com/Balmy-protocol/earn-core/pull/77),
[earn-periphery PR 133](https://github.com/Balmy-protocol/earn-periphery/pull/133)).

```diff
     function depositShares(uint256 depositAmount) external returns (uint256 credited) {
-        require(shares.transferFrom(msg.sender, address(this), depositAmount), "pull"); // STORY2
+        // FIX: no transfer here any more; the strategy pulls the shares after its fee snapshot
         uint256 assetsDeposited = _fees_deposited(address(shares), depositAmount);
@@
         if (performanceFeeBps == 0) {
             lastBalance = 0;
             isSet = false;
-            return depositAmount;
+            return _connector_deposit(depositAmount);
         }
-        uint256 currentBalance = shares.balanceOf(address(this)); // STORY3 deposit already included
-        uint256 performanceFee = _calculateFees(currentBalance, performanceFeeBps); // @> VULN: deposit counted as yield
-        // FIX: snapshot the balance before the user's transfer, and fee only the increase above that
-        assetsDeposited = depositAmount;
-        lastBalance = currentBalance + assetsDeposited; // STORY5 also double-counts the deposit
+        uint256 currentBalance = shares.balanceOf(address(this)); // balance before the deposit arrives
+        uint256 performanceFee = _calculateFees(currentBalance, performanceFeeBps); // only growth above lastBalance is yield
+        // FIX: the user's shares are pulled only now, after the fee snapshot above
+        assetsDeposited = _connector_deposit(depositAmount);
+        lastBalance = currentBalance + assetsDeposited; // balance before + the deposit
@@
+
+    /// The strategy pulls the deposit itself (Balmy's connector deposit step), after the fee snapshot.
+    function _connector_deposit(uint256 depositAmount) internal returns (uint256 assetsDeposited) {
+        require(shares.transferFrom(msg.sender, address(this), depositAmount), "pull");
+        assetsDeposited = depositAmount;
+    }
```

**Why it stops the exploit.** The overcharge needs the deposit to be inside `balanceOf` when
`_calculateFees` runs. With the fix the snapshot reads 0, the fee is 0, and the 100,000 shares
arrive afterwards. `lastBalance` becomes 0 + 100,000 instead of the double-counted 200,000. The
depositor is credited 100,000, so the PoC's own `require(credited == 95_000 ether)` reverts with
`credited` and the fee recipient receives 0 shares. Fees on real yield still apply.

**Provenance.** Cantina's recommendation was to not count newly deposited vault shares as yield.
Balmy's response changed the deposit flow so the strategy receives the tokens itself: PR 77 stops
the vault sending the user's tokens to the strategy, and PR 133 moves `safeTransferFrom` into
`ERC4626Connector._connector_deposit`, which runs after `ExternalFees` has read the balance. The
PoC's strategy has no separate vault, so the patch moves its `transferFrom` from `depositShares()`
into the equivalent helper.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie.sol](patch/src/test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie.sol);
[test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie_patch.sol](test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_share_deposit_pays_five_percent_immediately` (control, original code) | PASS: 95,000 credited, 5,000 shares to the fee recipient |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `credited`; fee recipient 0, depositor keeps 100,000; the same deposit made directly is credited 100,000 with `lastBalance` 100,000 |
| `test_patched_feeChargedOnYieldOnly` (fee still works) | PASS: deposits of 60,000 and 40,000 credited in full; after 10,000 of yield the next 50,000 deposit charges 500 (5% of the yield only) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the `_connector_deposit` call
that pulls the shares after the fee has been computed.

## How to reproduce

```bash
cd 46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie_exp
forge test -vv
```

`test_exploit_share_deposit_pays_five_percent_immediately` asserts a 95,000 credit and a 5,000 fee. `test_control_underlying_deposit_charges_no_yield_fee` asserts a full credit. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie.md
- Cantina report: https://cdn.cantina.xyz/reports/antina_balmy_november2024.pdf
