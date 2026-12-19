# Vibe — setVibeFees is open on the implementation

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Vibe |
| **Finding** | MixBytes, June 2023, AuditVault 27818 |
| **Vulnerable code** | `onlyMasterContractOwner` skips the check when `masterContract` is zero |
| **Harm** | A 1 ETH buy pays 1 ETH to the attacker. The owner fee of 500 bps pays the attacker 0. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`setVibeFees` is guarded by `onlyMasterContractOwner`. That modifier checks the master contract's owner only when `masterContract` is set. The implementation itself has no master. Anyone can set `vibeTreasury` to themselves and `feeTake` to 10000, the whole BPS range from the same report. A later 1 ETH purchase then forwards the entire payment as the fee.

## The vulnerable code

The audited fix, proposed at `MintSaleBase.sol` L69, is `require(msg.sender == owner())` for the no-master case. `feeTake` is a fraction of `BPS` (the medium finding requires `feeTake <= BPS`).

```solidity
modifier onlyMasterContractOwner() {
    if (masterContract != address(0)) {
        require(msg.sender == MintSaleBase(masterContract).owner(), "not owner");
    }
    _;
}

function setVibeFees(address vibeTreasury_, uint256 feeTake_) external onlyMasterContractOwner {
    // @> VULN: masterContract is 0, so this write is not limited to owner().
    vibeTreasury = vibeTreasury_;
    feeTake = feeTake_;
}
```

The buy splits the payment with that stored rate:

```solidity
uint256 fee = msg.value * feeTake / BPS;
```

## Root cause

The implementation is a real contract with its own storage, and the modifier treats "no master" as "no caller check". Fees are read from that storage on the purchase path. Whoever writes them first collects the fee until the owner overwrites the fields.

## Preconditions

The sale being configured is the implementation: `masterContract == address(0)`. The owner has not yet set the fee. No second transaction is required. The buyer pays 1 ETH after the write.

## Attack walkthrough

1. `masterContract` reads as address zero.
2. The attacker calls `setVibeFees(attacker, 10000)`.
3. The assignment stores that treasury and that rate. There is no `owner()` check.
4. `feeTake` is 10000.
5. A buyer calls `buy` with 1 ETH.
6. The fee is `1 ETH * 10000 / 10000`. The whole 1 ETH is sent to the attacker. Seller proceeds are 0.

Control: the fixed modifier reverts the attacker's call. The owner sets `feeTake` to 500. The same 1 ETH buy pays the protocol treasury 0.05 ETH and the seller 0.95 ETH. The attacker receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Implementation masterContract is address zero"] --> B["Attacker calls setVibeFees"]
    B --> C["VULN: treasury is the attacker and feeTake is 10000"]
    C --> D["A buyer pays 1 ETH"]
    D --> E["The fee is the full 1 ETH"]
    E --> F["Control feeTake 500 pays the attacker 0"]
```

## Impact

The buyer pays 1 ETH and the attacker treasury receives 1 ETH. The seller receives 0. At the owner's 500 bps rate the protocol would have received 0.05 ETH and the seller 0.95 ETH.

## Remediation

In `onlyMasterContractOwner`, when `masterContract` is zero, require `msg.sender == owner()`. Also reject `feeTake` above `BPS` and a zero treasury, which is the check MixBytes asked for on the setter.

## Fix

**Require the owner when setVibeFees has no master contract.** When `masterContract` is zero, `onlyMasterContractOwner` now requires `msg.sender == owner`. The constructor assigns that `owner` to a constant protocol admin instead of `msg.sender`. No storage variable is added (a constant takes no slot) and `setVibeFees` keeps the same signature. `FixedMintSaleBase` is unchanged.

```diff
 contract MintSaleBase {
     uint256 public constant BPS = 10000;
+    // FIX: protocol admin. Exploit deploys this sale, so owner must not be msg.sender.
+    address internal constant PROTOCOL_OWNER = 0x0000000000000000000000000000000000000e01;

     address public masterContract;
     address public owner;
     modifier onlyMasterContractOwner() {
         if (masterContract != address(0)) {
             require(msg.sender == MintSaleBase(masterContract).owner(), "not owner");
+        } else {
+            require(msg.sender == owner, "not owner");
         }
         _;
     }

     constructor() {
-        owner = msg.sender;
+        owner = PROTOCOL_OWNER;
     }

     function setVibeFees(address vibeTreasury_, uint256 feeTake_) external onlyMasterContractOwner {
-        // @> VULN: masterContract is 0, so this write is not limited to owner().
         vibeTreasury = vibeTreasury_;
         feeTake = feeTake_;
     }
```

**Why it stops the exploit.** The attack calls `setVibeFees(attacker, 10000)` on a sale whose `masterContract` is zero, then `buy` with 1 ETH. The new branch reverts that call with `not owner` before `vibeTreasury` or `feeTake` is written. `feeTake` stays 0, the attacker balance stays 0, the seller proceeds stay 0, and the buyer keeps the 1 ETH. The protocol admin can still set `feeTake` to 500: the same 1 ETH buy pays the treasury 0.05 ETH and leaves the seller 0.95 ETH.

**Provenance.** This is the check MixBytes says Vibe shipped in [985a426](https://github.com/vibexyz/vibe-contract/commit/985a4265c300124ada0a6ec557f64ff2c9526ac1): `require(msg.sender == owner())` in `onlyMasterContractOwner` when there is no master ([MintSaleBase.sol L69](https://github.com/vibexyz/vibe-contract/blob/d08057edbaf83b00d94dcaca2a05e3c44a45e4d9/contracts/mint/MintSaleBase.sol#L69) of the audited tree). The `vibe-contract` repository returns 404, so that commit diff could not be read; the patch follows the require the report says was fixed. The same commit is also cited for a separate medium finding that rejects a zero treasury and `feeTake` above `BPS`. Those checks do not stop this attack (`feeTake` 10000 equals `BPS`, and the treasury is nonzero), so they are not in this patch. The Remediation section above asks for both. One deviation from the shipped check: this PoC's `Exploit` deploys `MintSaleBase`, and the constructor set `owner = msg.sender`, so the attacker would be the owner and `require(msg.sender == owner)` would not block the model. The constructor takes no owner argument. The patched constructor therefore assigns `owner` to a constant protocol admin (`0x0000000000000000000000000000000000000e01`) instead of `msg.sender`. The synthetic stores `owner` as a public variable, so the check is `msg.sender == owner` rather than `owner()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb.sol](patch/src/test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb.sol);
[test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb_patch.sol](test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb_patch.sol)
runs the same `Exploit` against it.

```bash
cd 27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_open_fee_setter_takes_the_whole_payment` (control, original code) | PASS: attacker fee 1 ETH, seller proceeds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not owner`; attacker balance 0, `feeTake` 0, seller proceeds 0, buyer keeps 1 ETH |
| `test_patched_ownerFeeIsFivePercent` (functionality) | PASS: a non-owner reverts; the admin sets 500 bps; 1 ETH buy pays the treasury 0.05 ETH and the seller 0.95 ETH |
| `test_patched_masterOwnerCanSetFees` (functionality) | PASS: a clone still rejects a non-owner and lets the master owner set `feeTake` to 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed sale. "Go to the fix" stops on the `require(msg.sender == owner, "not owner")` that rejects the attacker's `setVibeFees`.

## How to reproduce

```bash
cd 27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Vibe/README.md
- Audited file: `contracts/mint/MintSaleBase.sol` at `d08057edbaf83b00d94dcaca2a05e3c44a45e4d9`
