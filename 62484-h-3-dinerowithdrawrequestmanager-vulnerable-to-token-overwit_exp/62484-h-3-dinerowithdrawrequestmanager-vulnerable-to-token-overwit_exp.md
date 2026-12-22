# Notional Exponent: the first Dinero finalizer takes the overlapped batch

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/incorrect-state-transition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 24 WETH taken from the next withdrawal. Attacker receives 64 on a 40 request. Victim is left with 16 of 40 |
| **Vulnerable contract** | `DineroWithdrawRequestManager._finalizeWithdrawImpl` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with 80 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Finalize redeems `upxETH.balanceOf(this, batchId)`, which is every request that landed in that batch |

## TL;DR

Pirex mints upxETH in 32 ETH batches. A 40 ETH redemption fills batch 1 with 32 and leaves 8 on the still-open batch 2. The next 40 ETH redemption adds 24 to that same batch 2 and opens batch 3 with 16. `_finalizeWithdrawImpl` walks the caller's batch range and redeems the manager's entire balance of each id. The first finalizer takes batch 2's 32, including the other user's 24. They receive 64 WETH. The victim receives 16.

## The vulnerable code

```solidity
for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
    uint256 assets = upxETH.balanceOf(address(this), i); // @> VULN
    if (assets == 0) continue;
    PirexETH.redeemWithUpxEth(i, assets, address(this));
    tokensClaimed += assets;
}
```

The judging fix records, at initiate time, how much of each batch belonged to that request, and finalizes only that amount.

## Root cause

`_initiateWithdrawImpl` returns `nonce << 240 | initialBatchId << 120 | finalBatchId`. The nonce makes the id unique. The claim does not. Two requests can share a batch because `_initiateRedemption` keeps minting into `batchId` until another 32 ETH has accumulated. Finalize ignores the per-request split and burns whatever the manager holds for that id.

## Preconditions

- `DEPOSIT_SIZE` is 32 ETH. Both users redeem 40 pxETH, so each request spans two batches and the ranges overlap on batch 2.
- Validators are already dissolved, so `canFinalizeWithdrawRequest` is true. The wait is not the bug. Pirex holds 80 ETH to pay both redemptions.

## Attack walkthrough

1. The attacker initiates 40 pxETH. Batch 1 is minted 32. Batch 2 is minted the 8 remainder. The stored range is 1 to 2.
2. The victim initiates 40 pxETH. Batch 2 grows by 24, to 32. Batch 3 is minted 16. The stored range is 2 to 3.
3. The attacker finalizes first. The loop redeems batch 1 (32) and batch 2 (32). They receive 64 WETH.
4. The victim finalizes. Batch 2 is empty. Batch 3 pays 16 WETH.
5. 24 WETH, the amount above the attacker's own 40, is transferred to the sink.

## Diagrams

```mermaid
flowchart TD
    A["Attacker redeems 40 pxETH into batches 1 and 2"] --> B["Victim redeems 40 pxETH into batches 2 and 3"]
    B --> C["Batch 2 now holds 8 from the attacker and 24 from the victim"]
    C --> D["VULN finalize redeems the whole balance of each batch in the range"]
    D --> E["Attacker receives 64 WETH"]
    E --> F["Victim receives only batch 3, which is 16 WETH"]
```

## Impact

The first user to finalize an overlapping batch is paid the other user's upxETH in that batch. Here that is 24 ETH. The victim asked to withdraw 40 ETH and receives 16. The attacker's fair share was 40. They keep 40 and the sink holds the stolen 24.

## Fix

**Give every Dinero withdrawal request its own upxETH holder.** `_initiateWithdrawImpl` now
deploys a `DineroCooldownHolder` for each request. The holder takes the request's pxETH, records
the batch range and calls `initiateRedemption` with itself as the receiver, so PirexETH mints the
request's upxETH to the holder instead of to the shared manager. The request id is the holder's
address. Finalize asks that holder to redeem its own balance, and `canFinalizeWithdrawRequest`
reads the holder's range and balance. Nothing else changes: the mocks, `Victim`, `Exploit` and the
Pirex batching loop are the vulnerable file byte for byte, and `s_batchNonce` keeps its slot
(unused). This is the design Notional shipped in
[notional-v4 PR #20](https://github.com/notional-finance/notional-v4/pull/20).

```diff
     function _initiateWithdrawImpl(address, uint256 amountToWithdraw, bytes calldata) internal returns (uint256) {
-        uint256 initialBatchId = PirexETH.batchId();
-        pxETH.approve(address(PirexETH), amountToWithdraw);
-        PirexETH.initiateRedemption(amountToWithdraw, address(this), false);
-        uint256 finalBatchId = PirexETH.batchId();
-        uint256 nonce = ++s_batchNonce;
-        require(initialBatchId < MAX_BATCH_ID);
-        require(finalBatchId < MAX_BATCH_ID);
-        // Initial and final batch ids may overlap between requests so the nonce is used to ensure uniqueness
-        return nonce << 240 | initialBatchId << 120 | finalBatchId;
+        // FIX: every request gets its own holder, so its upxETH never shares a balance with another request
+        DineroCooldownHolder holder = new DineroCooldownHolder(PirexETH, upxETH, pxETH, WETH);
+        pxETH.approve(address(holder), amountToWithdraw);
+        holder.startCooldown(amountToWithdraw);
+        return uint256(uint160(address(holder)));
     }
 
     function _finalizeWithdrawImpl(address, uint256 requestId) internal returns (uint256 tokensClaimed, bool finalized) {
         finalized = canFinalizeWithdrawRequest(requestId);
         if (finalized) {
-            (uint256 initialBatchId, uint256 finalBatchId) = _decodeBatchIds(requestId);
-            for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
-                uint256 assets = upxETH.balanceOf(address(this), i); // @> VULN: whole batch balance, not this request's share. FIX: use upxETHBalanceOfRequest[requestId][i].
-                if (assets == 0) continue;
-                PirexETH.redeemWithUpxEth(i, assets, address(this));
-                tokensClaimed += assets;
-            }
+            DineroCooldownHolder holder = DineroCooldownHolder(payable(address(uint160(requestId))));
+            // FIX: the holder redeems its own upxETH, which is only this request's share of each batch
+            (tokensClaimed, finalized) = holder.finalizeCooldown();
         }
-        WETH.deposit{value: tokensClaimed}();
     }
 
     function canFinalizeWithdrawRequest(uint256 requestId) public view returns (bool) {
-        (uint256 initialBatchId, uint256 finalBatchId) = _decodeBatchIds(requestId);
+        DineroCooldownHolder holder = DineroCooldownHolder(payable(address(uint160(requestId))));
+        uint256 initialBatchId = holder.initialBatchId();
+        uint256 finalBatchId = holder.finalBatchId();
         uint256 totalAssets;
         for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
             IPirexETH.ValidatorStatus st = PirexETH.status(PirexETH.batchIdToValidator(i));
             if (st != IPirexETH.ValidatorStatus.Dissolved && st != IPirexETH.ValidatorStatus.Slashed) {
                 return false;
             }
-            totalAssets += upxETH.balanceOf(address(this), i);
+            totalAssets += upxETH.balanceOf(address(holder), i);
```

The new holder, appended to the file (constructor stores the manager and the four token
addresses):

```solidity
    function startCooldown(uint256 amountToWithdraw) external {
        require(msg.sender == manager, "manager");
        require(initialBatchId == 0 && finalBatchId == 0);
        pxETH.transferFrom(manager, address(this), amountToWithdraw);
        initialBatchId = PirexETH.batchId();
        pxETH.approve(address(PirexETH), amountToWithdraw);
        PirexETH.initiateRedemption(amountToWithdraw, address(this), false);
        finalBatchId = PirexETH.batchId();
    }

    function finalizeCooldown() external returns (uint256 tokensClaimed, bool finalized) {
        require(msg.sender == manager, "manager");
        for (uint256 i = initialBatchId; i <= finalBatchId; i++) {
            uint256 assets = upxETH.balanceOf(address(this), i);
            if (assets == 0) continue;
            PirexETH.redeemWithUpxEth(i, assets, address(this));
            tokensClaimed += assets;
        }
        WETH.deposit{value: tokensClaimed}();
        WETH.transfer(manager, tokensClaimed);
        finalized = true;
    }
```

**Why it stops the exploit.** The batches still overlap: the attacker's holder gets 32 in batch 1
and 8 in batch 2, the victim's holder gets 24 in batch 2 and 16 in batch 3. But batch 2 is now
split across two holders, so `balanceOf(holder, 2)` is 8 for the attacker, not 32. The attacker's
finalize redeems 32 + 8 and is paid 40 WETH, not 64. The exploit's own check
`require(gotA == 64 ether, "A took 64")` reverts, the whole run is rolled back, and no WETH reaches
the sink. Run without that check, both requests are paid exactly 40 WETH in either finalize order.

**Provenance.** The finding recommended two mappings (`upxETHBalanceOfRequest`,
`latestUpxETHBalance`) that record each request's part of a batch. Notional fixed it differently
in PR #20 (merge commit `5e4786c`): each request's upxETH lives in its own `DineroCooldownHolder`
clone and the request id is the holder's address. The patch applies that design. Deviations,
forced by the reduction: the holder is created with `new` (the model has no `Clones` or
`AbstractWithdrawRequestManager` initializer), it pulls the pxETH with `transferFrom` after an
`approve` (the model's pxETH has no `transfer`), and `require(msg.sender == manager)` stands in for
`ClonedCoolDownHolder`'s manager-only modifier. The PR's other change in
`canFinalizeWithdrawRequest` (`>` to `>=` on `outstandingRedemptions`) is a separate issue and is
left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.sol](patch/src/test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.sol);
[test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit_patch.sol](test/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_first_finalizer_takes_the_overlapped_batch` (control, original code) | PASS: sink holds 24 WETH, the victim 16, the attacker keeps 40 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `A took 64`; sink and victim hold 0 WETH, Pirex keeps no ETH and the 80 ETH comes back |
| `test_patched_overlappingRequestsEachGetTheirOwn40` (functionality) | PASS: holders hold 32 + 8 and 24 + 16, both requests are paid 40 WETH in either finalize order, the manager keeps nothing |
| `test_patched_singleRequestAndHolderAccess` (functionality) | PASS: a 64 pxETH request spans batches 1 to 3 and is paid 64 WETH; direct calls to the holder revert `manager` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the attacker's
`holder.finalizeCooldown()` call in `_finalizeWithdrawImpl`, which now returns 40.

## How to reproduce

```bash
cd 62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit_exp
forge test -vv
```

`test_first_finalizer_takes_the_overlapped_batch` sends 80 ETH into `run`, then checks the sink holds 24 WETH, the victim holds 16, and the attacker keeps 40.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62484-h-3-dinerowithdrawrequestmanager-vulnerable-to-token-overwit.md
- Sherlock judging issue 297: https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/297
- Manager: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/82c87105f6b32bb362d7523356f235b5b07509f9/notional-v4/src/withdraws/Dinero.sol#L51
- Pirex loop: https://github.com/redacted-cartel/pirex-eth-contracts/blob/master/src/PirexEthValidators.sol#L923
- Fix: https://github.com/notional-finance/notional-v4/pull/20
