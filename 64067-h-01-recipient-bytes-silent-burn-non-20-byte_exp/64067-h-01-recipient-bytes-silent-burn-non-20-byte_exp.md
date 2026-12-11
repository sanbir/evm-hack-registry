# Toki Bridge — malformed recipient bytes silently burn tokens

> **Vulnerability classes:** vuln/input-validation/wrong-type · vuln/bridge/missing-validation · vuln/dos/frozen-funds
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64067-h-01-recipient-bytes-silent-burn-when-non-20-byte-payloads-p.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | A four-byte recipient burns 100 source units and credits no destination account. |
| Vulnerable contract | `TokiBridge.transfer` / `onRecv` in [test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol](test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Recipient payload type/length validation failure |

## TL;DR

The bridge accepts any non-empty recipient bytes, but the destination decoder accepts only 20-byte EVM addresses. Decode failure enters an unrecoverable branch without a retry/refund payload.

## Background

Bridge source accounting is debited before an IBC packet is delivered. Inputs that the destination cannot decode must be rejected at source or persisted for a recoverable refund.

## The vulnerable code

```solidity
function transfer(bytes calldata to, uint256 amount) external {
    require(to.length > 0 && to.length <= 1024, "recipient length");
    // @> VULN: arbitrary non-empty bytes are debited as if an address.
    sourceBalance[msg.sender] -= amount;
}
```

## Root cause

`_validateToLength` checks only broad bounds while destination `decodeAddress` requires exactly 20 bytes. The failure path emits no recoverable transfer payload.

## Preconditions

- A user submits a recipient payload of a length other than 20 bytes.
- Source accounting is burned/escrowed before destination decoding.
- Destination failure handling does not persist a refund.

## Attack walkthrough

1. Seed the source account with 100 units and transfer to `0xdeadbeef`.
2. Destination `onRecv` returns false for the four-byte payload.
3. Both balances are zero, proving silent loss at [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart LR
    U[User: 100] --> S[Source transfer accepts 4 bytes]
    S --> P[Packet arrives]
    P --> D[20-byte decode fails]
    D --> L[Unrecoverable; no refund]
```

## Remediation

Require `to.length == 20` for EVM destinations (or decode to `address` at source). If arbitrary payloads are supported, persist a complete retry/refund message on failure.

## Fix

**Accept only a 20-byte recipient at the source.** `transfer()` now requires `to.length == 20`,
the only length the destination's `onRecv()` can decode, instead of any non-empty payload up to
1024 bytes. The check stays on the same line with the same revert string; `onRecv()`, the storage
layout and the interface are unchanged.

```diff
     function transfer(bytes calldata to, uint256 amount) external {
         require(sourceBalance[msg.sender] >= amount, "balance");
-        // @> VULN: non-empty, bounded bytes are accepted instead of 20-byte EVM address.
-        require(to.length > 0 && to.length <= 1024, "recipient length");
+        // FIX: the destination decodes only 20-byte EVM addresses; reject any other length before debiting.
+        require(to.length == 20, "recipient length");
         sourceBalance[msg.sender] -= amount;
     }
```

**Why it stops the exploit.** The loss needs a recipient that passes the source check but fails
the destination decode, after the source balance has already been debited. With the fix the
four-byte `0xdeadbeef` recipient is refused by `transfer()` itself, which reverts with
`recipient length` before `sourceBalance` is touched. No packet with an undecodable recipient is
sent, `onRecv()` never reaches its unrecoverable branch, and the user keeps all 100 units.

**Provenance.** Shieldify's H-01 recommendation is to enforce `to.length == 20` (or decode to an
`address` at the source) on every entrypoint whose destination expects an EVM address; the patch
applies its first option to this PoC's `transfer()`. The team marked the finding Fixed at
fixes-review commit `6095a7d` of `datachainlab/toki-bridge-evm-contracts-poc`, but that
repository is not public and the commit is not in the public (archived)
`datachainlab/toki-bridge-evm-contracts`, so the code Toki shipped could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol](patch/src/test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol);
[test/64067-h-01-recipient-bytes-silent-burn-non-20-byte_patch.sol](test/64067-h-01-recipient-bytes-silent-burn-non-20-byte_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_malformed_recipient_burns_source_tokens` (control, original code) | PASS: 100 units debited for a 4-byte recipient, `onRecv` returns false, 100 lost |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `recipient length`; nothing debited or lost; a user seeded with 100 units keeps 100 |
| `test_patched_rejectsEveryNon20ByteRecipient` (length check) | PASS: 0-, 19-, 21- and 32-byte recipients all revert; balance stays 100 |
| `test_patched_twentyByteTransferStillDelivers` (bridge still works) | PASS: a 20-byte recipient is debited 100 at the source and credited 100 on the destination |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `transfer()` call that now
reverts.

## How to reproduce

```bash
cd evm-hack-registry/64067-h-01-recipient-bytes-silent-burn-non-20-byte_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #64067](https://github.com/Auditware/AuditVault/blob/main/findings/64067-h-01-recipient-bytes-silent-burn-when-non-20-byte-payloads-p.md)
- [Shieldify Toki Bridge review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Toki-Bridge-Security-Review.md)
- [Synthetic test](test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Toki-Bridge-Security-Review.md*
