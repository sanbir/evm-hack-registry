# Taiko L1 — proposer charges another account's prover fee

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Taiko L1 |
| **Finding** | Code4rena 2024-03 Taiko H-04, AuditVault 31932 |
| **Vulnerable code** | `AssignmentHook.onBlockProposed` fee `transferFrom` |
| **Harm** | Proposer A loses 40 TKO. Proposer B's prover receives it |
| **Chain** | local synthetic, one chain |

## TL;DR

`proposeBlock` only replaces `params.coinbase` when the caller passes the zero address. A later assignment hook pays the prover with `transferFrom(meta.coinbase, prover, fee)`. Proposer B sets coinbase to A, who has already approved the hook. A pays 40 TKO of B's prover fee. The control passes coinbase zero, so the proposer pays and A's balance does not move.

## The vulnerable code

```solidity
if (coinbase == address(0)) {
    coinbase = msg.sender;
}
chosenCoinbase = coinbase;
hook.onBlockProposed(prover, coinbase, proverFee);
```

```solidity
// @> VULN: ERC20 prover fee is pulled from meta.coinbase, which the proposer set
feeToken.transferFrom(coinbase, prover, proverFee);
```

The audited lines are `LibProposing`'s coinbase default and `AssignmentHook`'s ERC20 branch. Ether fees are not this bug. This reduction keeps one chain and the ERC20 pull.

## Root cause

Coinbase is caller-supplied metadata, and the hook treats it as the fee payer. Nothing checks that coinbase is `msg.sender`. An approval left on the hook from an earlier proposal is spendable by the next proposer.

## Preconditions

A holds 100 TKO and has approved the hook for 100 TKO. B is any proposer. The fee token is the assignment's `feeToken`, not ether.

## Attack walkthrough

1. A approves the hook for 100 TKO.
2. B calls `proposeBlock(A, B, 40 TKO)`.
3. The zero check does not fire. `chosenCoinbase` is A.
4. The hook `transferFrom`s 40 TKO from A to B.
5. A has 60 TKO left. B's balance rose by 40 TKO.

The control calls `proposeBlock(address(0), ...)`. Coinbase becomes the proposer, A is not charged.

## Diagrams

```mermaid
flowchart TD
    A["A approved the hook for 100 TKO"] --> B["B proposes with coinbase set to A"]
    B --> C["Zero coinbase check does not replace A"]
    C --> D["Hook transferFrom pulls 40 TKO from A"]
    D --> E["B's prover receives 40 TKO"]
    E --> F["A is left with 60 TKO"]
```

## Impact

A loses 40 TKO on a block A did not propose. The same allowance can be spent up to its remaining size. The control shows a proposal whose coinbase is the caller does not touch A.

## Remediation

Force `params.coinbase = msg.sender` whenever the supplied coinbase is not the caller. Pay the ERC20 fee from that caller, not from an arbitrary address.

## Fix

**Pull the ERC20 prover fee from the block proposer, not from meta.coinbase.** `proposeBlock`
passes its caller to the hook as `sender` (the stand-in for the `meta.sender` field), and
`AssignmentHook` pulls the fee from that address. The custom L2 coinbase stays allowed and is
still recorded; no state variable changes. This is the fix Taiko shipped
([taiko-mono PR #16327](https://github.com/taikoxyz/taiko-mono/pull/16327), merge commit `7423ffa`).

```diff
-    function onBlockProposed(address prover, address coinbase, uint256 proverFee) external {
+    function onBlockProposed(address prover, address coinbase, address sender, uint256 proverFee) external {
         lastCoinbase = coinbase;
         lastFee = proverFee;
-        // @> VULN: ERC20 prover fee is pulled from meta.coinbase, which the proposer set
-        feeToken.transferFrom(coinbase, prover, proverFee);
+        // FIX: the ERC20 prover fee is pulled from meta.sender, the proposer (msg.sender of proposeBlock)
+        feeToken.transferFrom(sender, prover, proverFee);
     }
```

```diff
         chosenCoinbase = coinbase;
-        hook.onBlockProposed(prover, coinbase, proverFee);
+        hook.onBlockProposed(prover, coinbase, msg.sender, proverFee); // FIX: pass the proposer as meta.sender
     }
```

**Why it stops the exploit.** B still names A as coinbase, and `proposeBlock` still keeps it.
But the hook now charges `sender`, which is B's Exploit contract. B never approved the hook and
holds no TKO, so the allowance subtraction underflows (Panic 0x11) and the whole proposal
reverts. A keeps its 100 TKO and its 100 TKO allowance; B's prover gets nothing.

**Provenance.** The Code4rena recommendation was to force `params.coinbase = msg.sender`. Taiko
kept the custom coinbase instead: PR #16327 adds `sender: msg.sender` to `BlockMetadata` in
`LibProposing` and changes the hook to `safeTransferFrom(_meta.sender, _blk.assignedProver, proverFee)`.
This reduction has no metadata struct, so the sender travels as an extra hook argument. The real
hook only accepts calls from the TaikoL1 contract (`onlyFromNamed("taiko")`); this reduction
leaves that guard out in both the vulnerable and the patched copy.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b.sol](patch/src/test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b.sol);
[test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b_patch.sol](test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: A loses 40 TKO, B's prover gains 40 TKO, A has 60 TKO left |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic 0x11; A keeps 100 TKO and its 100 TKO allowance, B gets 0 |
| `test_patched_proposerPaysFeeWithCustomCoinbase` (functionality) | PASS: proposer names A as coinbase and pays the 40 TKO fee itself; A's balance and allowance unchanged; a zero coinbase still defaults to the proposer |
| `test_patched_controlFlowStillWorks` (functionality) | PASS: the PoC's control proposal (coinbase zero) pays 40 TKO from the proposer, A untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `transferFrom` that now charges
the proposer instead of A.

## How to reproduce

```bash
cd 31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b_exp
forge test -vv
```

## Sources

- AuditVault finding 31932
- https://code4rena.com/reports/2024-03-taiko
- code-423n4/2024-03-taiko `AssignmentHook.sol` and `LibProposing.sol` at `0d081a40`
