# Payable delegatecall loop reuses `msg.value` — value-accounting hazard

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/logic/state-update
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.md -->
<!-- date: 2021-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Future value-sensitive logic can count one payment multiple times |
| **Vulnerable contract** | `Ladle.batch` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Ladle` via `Exploit` |
| **Attack tx** | `Exploit.run{value: 1 ether}()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-06 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Payable delegatecall loop retains original value |

## TL;DR

Every `delegatecall` in a payable batch inherits the original `msg.value`. The reduction calls a hypothetical value-sensitive `credit()` twice and records two ether of credit from one ether supplied.

## Background

Yield V2 did not use `msg.value` meaningfully at review time, but a later refactor could turn this into an accounting exploit. The PoC makes that future-use hazard explicit.

## The vulnerable code

```solidity
for (uint256 i; i < calls.length; ++i) {
    (bool success,) = address(this).delegatecall(calls[i]); // @> msg.value retained
    require(success);
}
```

## Root cause

The batch abstraction does not constrain or account for value across delegated subcalls; each sees the same transaction value.

## Preconditions

- A payable function is reachable through `batch`.
- That function uses `msg.value` to update balances or permissions.

## Attack walkthrough

1. `Exploit` sends one ether to `batch` with two `credit()` calls.
2. Both delegated calls observe `1 ether` and increment `credited`.
3. The `Proof` event at [output.txt:381](output.txt) shows 2 ether credited.

## Diagrams

```mermaid
sequenceDiagram
    participant E as Exploit
    participant L as Ladle.batch
    E->>L: 1 ETH + [credit, credit]
    L->>L: delegatecall credit (msg.value = 1 ETH)
    L->>L: delegatecall credit (msg.value = 1 ETH)
    L-->>E: credited = 2 ETH
```

## Remediation

Make batch non-payable unless value semantics are explicit, pass a per-call value budget, or enforce that at most one delegated call consumes `msg.value`.

## Fix

**Credit the ETH that actually arrived, not msg.value.** `credit()` stops reading `msg.value` and
credits the part of the Ladle's ETH balance that has not been credited yet, tracked by one new
state variable (`accounted`) appended after `credited`. `withdraw()` resets that counter when it
empties the balance. `batch()`, the interface and the slots of the existing variables are unchanged.

```diff
     uint256 public credited;
+    uint256 private accounted; // FIX: the part of the ETH balance that has already been credited
     function batch(bytes[] calldata calls) external payable returns (bytes[] memory results) {
         results = new bytes[](calls.length);
         for (uint256 i; i < calls.length; ++i) {
             // @> Every delegatecall retains the original msg.value.
             (bool success, bytes memory result) = address(this).delegatecall(calls[i]);
             require(success, "batch call failed");
             results[i] = result;
         }
     }
-    function credit() external payable { credited += msg.value; }
-    function withdraw(address payable to) external { to.transfer(address(this).balance); }
+    function credit() external payable {
+        // FIX: credit the ETH that actually arrived, not msg.value. Every delegated call in a
+        // batch sees the same msg.value, but the ETH reaches the balance only once.
+        uint256 amount = address(this).balance - accounted;
+        accounted += amount;
+        credited += amount;
+    }
+    function withdraw(address payable to) external { accounted = 0; to.transfer(address(this).balance); } // FIX: the balance leaves, so reset the credited part
```

**Why it stops the exploit.** `batch` still delegatecalls `credit()` twice and both calls still
see `msg.value` = 1 ETH. That ETH reaches the balance once: the first call credits it, the second
finds 0 new ETH and credits nothing. `credited` ends at 1 ETH for 1 ETH paid, so the run's check
that it was credited twice (`require(credited == msg.value * 2)`) reverts with
`msg.value not retained` and the whole run is rolled back.

**Provenance.** Trail of Bits (TOB-YP2-002) recommended only documenting the risk. The report's
Fix Log marks the finding "Partially fixed" in vault-v2 commit `e46a3ae`, which adds a comment that
modules cannot use `msg.value` because of `batch`; no code change. Yield's Ladle keeps `batch`
payable and never reads `msg.value` in a batched step: `joinEther` wraps and forwards
`address(this).balance`
([yieldprotocol/vault-v2, Ladle.sol](https://github.com/yieldprotocol/vault-v2/blob/master/src/Ladle.sol)).
The patch applies that pattern to the PoC's value-sensitive `credit()`. Because this Ladle keeps
the ETH (Yield's forwards it), it needs the `accounted` counter and the reset in `withdraw()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.sol](patch/src/test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.sol);
[test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai_patch.sol](test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1 ETH supplied, 2 ETH credited |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `msg.value not retained`, the caller keeps its 1 ETH; the same `[credit, credit]` batch on a patched Ladle credits 1 ETH |
| `test_patched_creditCountsEachPaymentOnce` (functionality) | PASS: direct credit 1 ETH, batched credit 2 ETH (total 3), zero-value credit adds nothing, withdraw returns all 3 ETH, a later 0.5 ETH credit counts (total 3.5) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Ladle. "Go to the fix" stops on the `batch` call, where the two
delegated `credit()` calls now credit 1 ETH in total.

## How to reproduce

```bash
cd evm-hack-registry/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.md)
- [Trail of Bits Yield V2 review](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf)
- [Synthetic test](test/16976-use-of-delegatecall-in-a-payable-function-inside-a-loop-trai.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf*
