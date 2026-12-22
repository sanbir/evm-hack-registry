# Camp: the bridge fee is taken from the next depositor

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar.md -->
<!-- date: 2025-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 10 ETH fee is paid out of Bob's 100 ETH deposit. 90 ETH of that deposit is stuck and Bob receives 0 |
| **Vulnerable contract** | `CampBridge.send` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | send pays principal plus a fee that bridgeOut never collected |

## TL;DR

bridgeOut accepts msg.value equal to _originalAmount and does not collect the fee that send later pays. send computes a 10 percent fee and pays principal plus fee from the contract balance. Alice deposits 100 ETH and Bob deposits 100 ETH. Alice's send pays her 100 and pays a 10 ETH fee. The bridge has 90 ETH left. Bob's send needs 110 ETH, so it cannot run. Bob receives 0. The 90 ETH stays in the bridge. The control requires the deposit to include the 10 percent fee. Both users pay 110, both receive 100, and the fee recipient receives 20 from those payments.

## Background

Quantstamp's Camp review, 31 July 2025 through 1 August 2025, the companion finding to the missing msg.value check. send and _bridgeNativeTokens charge fees on top of the _originalAmount recorded by bridgeOut. Nothing in the deposit checks that msg.value covers the fee. The contract can run out of balance while deposits are still queued. The client fixed the accounting in 95fad25 and 3f19c06. This run keeps the principal check, so the only shortfall is the fee, and shows that fee coming out of the next deposit.

## The vulnerable code

```solidity
uint256 fee = item.amount * FEE_BPS / 10_000;
uint256 total = item.amount + fee;
require(address(this).balance >= total, "short");
// @> VULN: the bridge fee is paid from pooled deposits, not from this msg.value
(bool paidUser,) = item.user.call{value: item.amount}("");
require(paidUser, "user");
(bool paidFee,) = address(feeSink).call{value: fee}("");
```

## Root cause

The fee is computed at send time and paid from address(this).balance. bridgeOut only escrowed the principal. The extra value is whoever deposited after this user.

## Preconditions

- The bridge fee is 10 percent of the principal.
- bridgeOut accepts exactly the principal.
- At least two deposits are queued, so the first send can pay its fee from the second deposit.

## Attack walkthrough

1. Alice deposits 100 ETH. Bob deposits 100 ETH. The bridge holds 200.
2. Alice's fee is 10 ETH. Her send needs 110.
3. She is paid 100. The fee recipient is paid 10. The bridge holds 90.
4. Bob is still queued for 100 and would also owe a 10 fee, 110 in total. 90 is not enough.
5. Bob's balance is 0. His 90 ETH remainder cannot complete a bridge.
6. The control collects 110 from each user. Both receive 100. Nothing is stuck.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each deposit 100 ETH"] --> B["Bridge escrow is 200 ETH"]
    B --> C["Alice send needs 100 principal plus a 10 fee"]
    C --> D["VULN pays the 10 fee from the pooled balance"]
    D --> E["Fee recipient holds 10 ETH"]
    E --> F["90 ETH is left and Bob needs 110"]
    F --> G["Bob receives 0 and 90 ETH is stuck"]
    A --> H["Control collects the fee in the deposit"]
    H --> I["Both users receive 100 and nothing is stuck"]
```

## Impact

Bob deposited 100 ETH and received 0. 10 ETH of his deposit was paid to the fee recipient to cover Alice's bridge, and the other 90 ETH is stuck because his own bridge needs 110. Alice was paid in full. The control pays both users 100 and takes the fees from their own deposits.

## Remediation

Require msg.value to cover _originalAmount plus the fee inside bridgeOut, and pay the fee from that deposit. The control does this.

## Fix

**Require each bridgeOut deposit to include the bridge fee.** `bridgeOut` now requires
`msg.value` to equal `originalAmount` plus the 10% fee that `send()` pays later. Only that one
line changes: `send()`, the queue, the storage layout and the interface stay the same.

```diff
     function bridgeOut(uint256 originalAmount) external payable {
-        require(msg.value == originalAmount, "principal");
+        require(msg.value == originalAmount + originalAmount * FEE_BPS / 10_000, "principal plus fee");
         queue.push(Deposit({user: msg.sender, amount: originalAmount}));
     }
```

**Why it stops the exploit.** The attack relies on a deposit that escrows only its principal,
so the 10 ETH fee paid by Alice's `send()` has to come from Bob's 100 ETH. With the fix, Alice's
Depositor sends 100 ETH for a 100 ETH bridge, `bridgeOut` reverts with `principal plus fee`, and
the whole `run()` is rolled back: nothing is queued, the fee recipient receives 0 and no deposit
pays another user's fee. Deposits of 110 ETH for 100 ETH are accepted, and both users bridge
their 100 ETH in full.

**Provenance.** Quantstamp recommended checking `msg.value` in `bridgeOut` so that the deposit
covers the incurred fees ([Quantstamp Camp report](https://certificate.quantstamp.com/full/camp/ae830654-5f2b-4d21-aba2-1de572092da6/index.html)).
Camp marked the finding fixed in commits `95fad25` and `3f19c06`, but its repository is not
public, so the patch applies the recommendation to this model. It is the same check as the
PoC's `CampBridgeFixed` control, written on one line so the rest of the file keeps its line numbers.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar.sol](patch/src/test/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar.sol);
[test/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar_patch.sol](test/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fee_comes_out_of_the_next_deposit` (control, original code) | PASS: fee recipient takes 10 ETH, 90 ETH stays in the bridge, Bob receives 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `principal plus fee`; bridge and fee recipient hold 0, the 200 ETH never leaves the caller |
| `test_patched_feePrepaidBothUsersBridge` (functionality) | PASS: two 110 ETH deposits, both users receive 100 ETH, fee recipient 20 ETH, bridge 0 |
| `test_patched_principalOnlyDepositRejected` (functionality) | PASS: deposits of 100 ETH and 110 ETH + 1 wei for a 100 ETH bridge are both refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `bridgeOut` check that refuses
Alice's principal-only deposit.

## How to reproduce

```bash
cd 62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar_exp
forge test -vv
```

test_exploit_fee_comes_out_of_the_next_deposit asserts the fee recipient holds 10 ETH, the bridge holds 90 ETH, and Bob holds 0. test_control_collects_the_fee_up_front asserts both users receive 100 and the bridge holds 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar.md
- Quantstamp Camp report, July 2025: https://certificate.quantstamp.com/full/camp/ae830654-5f2b-4d21-aba2-1de572092da6/index.html
