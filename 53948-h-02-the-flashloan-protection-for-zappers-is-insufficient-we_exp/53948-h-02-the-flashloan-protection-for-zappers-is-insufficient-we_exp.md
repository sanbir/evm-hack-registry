# A flash loan can unwind someone else's Bold trove through the zapper

> **Vulnerability classes:** vuln/defi/flash-loan · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 60 COLL of trove equity sent to the attacker. The trove had 100 collateral and 40 debt |
| **Vulnerable contract** | `Zapper.receiveFlashLoanOnLeverDownTrove` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Flash-loan callback trusts only the provider |

## TL;DR

`receiveFlashLoanOnLeverDownTrove` requires `msg.sender == flashLoanProvider` and then unwinds whatever trove the payload names, paying the equity to whatever receiver the payload names. Anyone can call the provider and point it at the zapper. A trove with 100 collateral and 40 debt pays 60 COLL to the attacker. The fixed zapper also requires an operation id that only its own `leverDown` sets, so the same call reverts and the collateral stays at 100.

## Background

Alex The Entreprenerd's Recon review of Liquity Bold (2025-03-23, H-02) shows the Balancer flash loan delivering tokens to any recipient and calling that recipient back. The zapper's lever-down callback only checks that the caller is the flash-loan provider. It does not check that the zapper itself started the loan. The provider will call whatever recipient the attacker passed.

## The vulnerable code

```solidity
function receiveFlashLoanOnLeverDownTrove(LeverDownTroveParams memory _params, uint256 _effectiveFlashLoanAmount)
    external
{
    require(msg.sender == address(flashLoanProvider), "LZ: Caller not FlashLoan provider");
    // @> VULN: any flash loan can name the trove and the receiver; the zapper did not start this call
    pulled = trove.take(_params.troveOwner, _params.receiver);
}
```

The report's fix binds the callback to an operation the zapper started:

```diff
     require(msg.sender == address(flashLoanProvider), "LZ: Caller not FlashLoan provider");
+    require(operationId == 1, "callback was started by this contract");
     pulled = trove.take(_params.troveOwner, _params.receiver);
```

## Root cause

The provider check proves the call came from the flash-loan contract. It does not prove the zapper requested that loan. `flashLoan` is permissionless and the recipient is an argument, so the attacker can make the provider satisfy the check while supplying the victim and the receiver.

## Preconditions

- A trove holds 100 COLL against 40 of debt. Equity is 60.
- The zapper is allowed to take that trove when its callback runs.
- The flash-loan provider will call any recipient the attacker names.

## Attack walkthrough

1. The attacker calls `flashLoan(zapper, 40, abi.encode(victim, attacker))`.
2. The provider calls `receiveFlashLoanOnLeverDownTrove` on the zapper.
3. `msg.sender` is the provider, so the require passes.
4. `trove.take` clears the victim's 100 collateral and 40 debt.
5. Equity of 60 COLL is transferred to the attacker.

## Diagrams

```mermaid
flowchart TD
    A["Victim trove has 100 collateral and 40 debt"] --> B["Attacker calls flashLoan with the zapper as recipient"]
    B --> C["Provider calls the lever-down callback"]
    C --> D["msg.sender check passes"]
    D --> E["Trove equity of 60 is sent to the attacker"]
```

## Impact

The attacker receives 60 COLL and the victim's collateral is 0. The victim did not request the unwind. The fixed zapper reverts `callback was started by this contract` on the same payload, leaves collateral at 100, and pays 0.

## PoC

```bash
cd 53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we_exp
forge test -vv
```

`test_exploit_unsolicited_flash_loan_extracts_equity` asserts 60 was taken, the caller received 60, and the victim collateral is 0. `test_control_operation_id_blocks_the_flash_loan` asserts the fixed zapper reverts and the collateral stays 100.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we.md
- Recon report (Bold, 2025-03-23): https://github.com/solodit/solodit_content/blob/main/reports/Recon%20Audits/2025-03-23-bold-report.md
- Upstream: https://github.com/liquity/bold/blob/57c2f13fe78f914cab3d9736f73b4e0ffc58e022/contracts/src/Zappers/LeverageWETHZapper.sol

## Fix

**Call back only the contract that started the flash loan.** `FlashLoanProvider` stores `msg.sender` in `receiver` and reverts with `Flash loan not properly initiated` unless the named recipient is that caller. It then calls the cached receiver and clears the slot. `flashLoan` keeps the same arguments. `Zapper` gains `leverDown`, which only the trove owner can call; that call is what makes the provider call the zapper back. `ZapperFixed` is unchanged.

```diff
 contract FlashLoanProvider {
+    // Initiator of the in-flight loan. Cleared before the callback (CEI).
+    address public receiver;
+
     function flashLoan(address recipient, uint256 amount, bytes calldata userData) external {
+        // FIX: call back the initiator, never a caller-chosen recipient
+        receiver = msg.sender;
+        require(recipient == receiver, "Flash loan not properly initiated");
         LeverDownTroveParams memory params = abi.decode(userData, (LeverDownTroveParams));
-        ILever(recipient).receiveFlashLoanOnLeverDownTrove(params, amount);
+        address receiverCached = receiver;
+        receiver = address(0);
+        ILever(receiverCached).receiveFlashLoanOnLeverDownTrove(params, amount);
     }
 }

+    // Owner entry. The provider then calls back this contract, because msg.sender is the zapper.
+    function leverDown(address troveOwner, address to) external {
+        require(msg.sender == troveOwner, "LZ: Caller not trove owner");
+        flashLoanProvider.flashLoan(address(this), 40, abi.encode(LeverDownTroveParams(troveOwner, to)));
+    }
+
     function receiveFlashLoanOnLeverDownTrove(LeverDownTroveParams memory _params, uint256 _effectiveFlashLoanAmount)
         external
     {
```

**Why it stops the exploit.** `run()` still calls `flashLoan` with the zapper as recipient and a payload that names the victim and the attacker. `receiver` is the exploit, so `recipient == receiver` fails and the call reverts with `Flash loan not properly initiated` before `receiveFlashLoanOnLeverDownTrove`. The trove stays at 100 collateral and 40 debt. The attacker's COLL balance stays 0.

**Provenance.** This is the fix Liquity shipped in `BalancerFlashLoan` ([commit d72dcb1](https://github.com/liquity/bold/commit/d72dcb1bb2c8cbefd5ea37350d921d1bb7736da1)), which ChainSecurity records as CS-BOLD-002 corrected in Version 2. [Version 4](https://github.com/liquity/bold/commit/ce0128a31922b4f7f5d79efb57ca6d1cfe6616d0) clears `receiver` before the callback. Recon's recommended sample is an operation id on the zapper callback (`callback was started by this contract`); that sample stays in `ZapperFixed`. This provider has no separate vault callback, so the recipient argument the exploit already passes is rejected when it is not the initiator. The synthetic zapper had no owner entry. Shipped `leverDownTrove` checks the caller with `_requireSenderIsOwnerOrRemoveManagerAndGetReceiver` before `makeFlashLoan`. Here that check is `msg.sender == troveOwner`, because this model has no trove NFT. The Impact section's revert string is the report's sample. The patched run reverts with `Flash loan not properly initiated`.

**Verified with Foundry.** The patched copy is [patch/src/test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we.sol](patch/src/test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we.sol). [test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we_patch.sol](test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we_patch.sol) runs the same `Exploit` against it.

```bash
cd 53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unsolicited_flash_loan_extracts_equity` (control, original code) | PASS: 60 COLL extracted, caller balance 60, victim collateral 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Flash loan not properly initiated`; collateral stays 100, debt stays 40, attacker balance 0 |
| `test_patched_ownerLeverDownPaysEquity` (owner lever-down) | PASS: a stranger reverts `LZ: Caller not trove owner`; the owner receives 60 COLL and the trove is cleared |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed provider. "Go to the fix" stops on the `require` that rejects the zapper as recipient.
