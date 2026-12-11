# Berally Pass: the buyer picks the referral paid from the protocol fee

> **Vulnerability classes:** `vuln/defi/fee-manipulation` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 0.01 ETH of a 0.05 ETH protocol fee paid to the buyer's own referral |
| **Vulnerable contract** | `Passes.buyPasses` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with 1 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Caller-selected referral paid out of the protocol fee |

## TL;DR

`initialize` sets `protocolFeePercentage` to 5e16, `managerFeePercentage` to 5e16, and `referralFeePercent` to 1e16. `buyPasses` and `sellPasses` let the caller choose `referral`. On a 1 ETH pass the referral fee is 0.01 ETH, subtracted from the 0.05 ETH protocol fee, and sent to that address. The treasury receives 0.04 ETH. Passing `address(0)` leaves the treasury with the full 0.05 ETH.

## Background

Shieldify's Berally Pass review, finding H-01. The fee split is in `Passes.sol` at commit `73ec1b6ee0b2d9d8fc645529cf3ce10d00792422`. The team said the referral would be set by an admin.

## The vulnerable code

```solidity
uint256 referralFee = 0;
if (referral != address(0)) {
    referralFee = price * referralFeePercent / 1 ether; // @> VULN
    protocolFee -= referralFee;
}
(bool success3,) = referral.call{value: referralFee}("");
```

`price` is the 1 ETH pass. `referralFeePercent / 1 ether` is 1 percent.

The fix is an admin-set referral. A zero referral pays no referral fee.

## Root cause

The fee recipient is an argument of the trade. The protocol fee is reduced by whatever the caller assigns to themselves.

## Preconditions

- `referralFeePercent` is 1e16 and `protocolFeePercentage` is 5e16, the values from `initialize`.
- The caller sends exactly 1 ETH and passes a contract they control as `referral`.

## Attack walkthrough

1. `buyPasses` prices one pass at 1 ETH. The protocol fee is 0.05 ETH and the manager fee is 0.05 ETH.
2. The non-zero referral sets `referralFee` to 0.01 ETH and subtracts it from the protocol fee.
3. The referral contract receives 0.01 ETH. The treasury receives 0.04 ETH.
4. The control uses `address(0)`. The treasury receives 0.05 ETH and the referral receives nothing.

## Diagrams

```mermaid
flowchart TD
    A["Buyer calls buyPasses with their own referral"] --> B["Protocol fee is computed as 0.05 ETH"]
    B --> C["VULN referralFee is 0.01 ETH to the caller"]
    C --> D["Protocol fee is reduced to 0.04 ETH"]
    D --> E["Referral contract receives 0.01 ETH"]
    E --> F["Treasury is short the referral cut"]
```

## Impact

Of the 0.05 ETH protocol fee on this pass, 0.01 ETH is paid to the buyer. The treasury balance is 0.04 ETH. Every buy or sell with a self-referral repeats the split. A zero referral pays the treasury the full 0.05 ETH.

## Fix

**Pay the referral fee only to an admin-set referral address.** `buyPasses` keeps its
signature, but its `referral` argument no longer decides who is paid: the referral cut goes to
`referralAddress`, a new state variable that only the owner can set with `setReferralAddress`.
The two new variables are appended after the existing ones, so the storage layout and the ABI
of `buyPasses` are unchanged.

```diff
-    function buyPasses(address _manager, uint256 amount, uint256 factor, address referral) public payable {
+    function buyPasses(address _manager, uint256 amount, uint256 factor, address /* referral: no longer decides the payout */) public payable {
         require(amount == 1 && factor == 100, "quote");
         uint256 price = 1 ether;
         require(msg.value == price, "value");
         uint256 protocolFee = price * protocolFeePercentage / 1 ether; // [S2]
         uint256 managerFee = price * managerFeePercentage / 1 ether;
         uint256 referralFee = 0;
-        if (referral != address(0)) {
-            referralFee = price * referralFeePercent / 1 ether; // @> VULN: [S3] the buyer chooses referral and takes this cut of the protocol fee.
+        if (referralAddress != address(0)) { // FIX: the admin-set referralAddress, not a buyer argument, decides the referral payout.
+            referralFee = price * referralFeePercent / 1 ether; // [S3] paid only to the admin-set referralAddress.
             // FIX: only an admin-set referral receives referralFee.
             protocolFee -= referralFee; // [S4]
         }
-        (bool success3,) = referral.call{value: referralFee}(""); // [S5]
+        (bool success3,) = referralAddress.call{value: referralFee}(""); // [S5]
         (bool success1,) = treasury.call{value: protocolFee}("");
         (bool success2,) = _manager.call{value: managerFee}("");
         require(success1 && success2 && success3, "Unable to send funds");
     }
+
+    // FIX: the referral paid out of the protocol fee is set by the admin (appended state, layout unchanged).
+    address public owner = msg.sender;
+    address public referralAddress;
+
+    function setReferralAddress(address _referralAddress) external {
+        require(msg.sender == owner, "not owner");
+        referralAddress = _referralAddress;
+    }
```

**Why it stops the exploit.** The attack only works because the buyer names their own
contract as `referral`. With the fix that argument is ignored: no referral address has been
set, so `referralFee` stays 0, nothing is subtracted from the 0.05 ETH protocol fee and the
buyer's referral contract receives nothing. The exploit's own check
`require(address(referral).balance == 0.01 ether, ...)` then reverts with
`stole 0.01 ETH of protocol fee` and the purchase is rolled back. The same buy made outside the
exploit sends the treasury the full 0.05 ETH.

**Provenance.** Shieldify's recommendation for H-01: an admin-controlled function that sets the
referral address
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Berally-Pass-Security-Review.md)).
Berally marked the finding Fixed and the report names a fix-review commit (`54f1f20` in
`berally/berally-passes-smartcontract`), but that repository and the reviewed one are not
public, so the shipped code could not be checked; the patch is our implementation of the
recommendation. In this PoC the `Exploit` contract deploys `Passes` and so becomes its owner;
the attack does not call `setReferralAddress`, so the fix does not rely on the owner check to
block it. The PoC models only `buyPasses`; the real `sellPasses` takes a `referral` argument too
and needs the same change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals.sol](patch/src/test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals.sol);
[test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals_patch.sol](test/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_self_referral_takes_protocol_cut` (control, original code) | PASS: buyer's referral 0.01 ETH, treasury 0.04 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stole 0.01 ETH of protocol fee`; the same buy outside the exploit pays the referral 0 and the treasury 0.05 ETH |
| `test_patched_adminSetReferralIsPaid` (functionality) | PASS: a non-owner cannot set the referral; with the owner's partner set, the partner gets 0.01 ETH, the buyer's pick 0, the treasury 0.04 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the referral check, which now
reads the admin-set `referralAddress`.

## How to reproduce

```bash
cd 45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals_exp
forge test -vv
```

`test_exploit_self_referral_takes_protocol_cut` asserts 0.01 ETH on the referral and 0.04 ETH on the treasury. `test_control_no_referral_pays_full_protocol_fee` asserts 0.05 ETH. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45971-h-01-users-can-steal-part-of-protocol-fees-through-referrals.md
- Report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Berally-Pass-Security-Review.md
- Passes.sol: https://github.com/berally/smartcontract/blob/73ec1b6ee0b2d9d8fc645529cf3ce10d00792422/passes/contracts/Passes.sol
