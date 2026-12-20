# HandleTokenMintAndSwap decodes a 1,000 token mint and credits 0

> **Vulnerability classes:** vuln/logic/state-update
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51373-incomplete-implementation-of-handletokenmintandswap-in-maste.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A TokenMintAndSwap for 1,000 tokens is decoded and the user receives 0. Control mints 1,000 |
| **Vulnerable contract** | `MasterSpotter.HandleTokenMintAndSwap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The handler decodes the event and returns without minting |

## TL;DR

`HandleTokenMintAndSwap` abi-decodes the spotter payload, then decodes `TokenMintAndSwap` into a recipient and an amount. The body is the `TODO handle?` return from the Halborn quote. A payload that says mint 1,000 tokens leaves the user at 0. The control handler mints those 1,000 tokens to the user.

## Background

Halborn reviewed Entangle Trillion. `MasterSpotter.HandleTokenMintAndSwap` is the spotter entry for a token mint-and-swap event. The quoted function decodes `(bytes32, uint256, uint256, bytes32, bytes)` and then `DecodeTokenMintAndSwap`, and returns. The report says the event is not processed. This reduction keeps that decode and treats the inner payload as `(recipient, amount)`, which is the mint the function name is supposed to perform.

## The vulnerable code

```solidity
function HandleTokenMintAndSwap(bytes calldata b) external returns (uint256 credited) {
    (,,,, bytes memory eventParams) = abi.decode(b, (bytes32, uint256, uint256, bytes32, bytes));
    (address recipient, uint256 amount) = abi.decode(eventParams, (address, uint256));
    seenUser = recipient;
    seenAmount = amount;
    // @> VULN: TokenMintAndSwap is decoded and then dropped
    credited = 0;
}
```

The control function assigns `credited = amount` and mints that amount to `recipient`.

## Root cause

Decoding the event is not handling it. `seenAmount` proves the 1,000 was read. The next write is `credited = 0`, and the token is never minted, so the user balance stays 0.

## Preconditions

- The payload is the quoted outer tuple plus an inner `(recipient, 1000 ether)` mint.
- The handler is invoked in this transaction. No other role check is required to show the drop. The original function is `onlyRole(SPOTTER)`; the spotter is the intended caller.
- The control handler receives the same payload.

## Attack walkthrough

1. The buggy handler returns credited 0 ([output.txt:9](output.txt)). The user balance stays 0 ([output.txt:11](output.txt)).
2. The control handler mints 1000000000000000000000 ([output.txt:13](output.txt)).
3. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Event["Payload says mint 1000 to the user"] --> Decode["Handler decodes recipient and amount"]
    Decode --> Drop["credited is written as 0"]
    Drop --> Zero["User balance stays 0"]
    Zero --> Control["Control mints the 1000"]
```

## Impact

The user named in the event does not receive the 1,000 tokens the payload described. The handler still returns success with credited 0. The completed handler mints 1,000 to that user.

## Remediation

After `DecodeTokenMintAndSwap`, mint `amount` to the recipient and perform the swap the event names. Do not return on the `TODO`.

```diff
-    credited = 0;
+    credited = amount;
+    token.mint(recipient, credited);
```

## Fix

**Mint the decoded TokenMintAndSwap amount to the recipient.** `HandleTokenMintAndSwap` now sets `credited` to the decoded `amount` and calls `token.mint(recipient, credited)`. Storage layout and the external interface are unchanged. `FixedSpotter` in the same file already performed this mint as the control.

```diff
         seenUser = recipient;
         seenAmount = amount;
-        // @> VULN: TokenMintAndSwap is decoded and then dropped
-        credited = token.balanceOf(recipient);
+        credited = amount; // FIX: credit the decoded TokenMintAndSwap amount
+        token.mint(recipient, credited);
```

**Why it stops the exploit.** `run()` still sends a payload that names the user and 1,000 tokens. The patched handler mints those 1,000 tokens and returns `credited = 1000000000000000000000`. The PoC's `require(credited == 0, "credited")` then reverts, so the dropped-mint marker is never written to the sink. Called without that assertion, the same handler credits the recipient.

**Provenance.** Halborn recommended implementing the missing `TokenMintAndSwap` handler after the decode ([Entangle Trillion assessment](https://www.halborn.com/audits/entangle-labs/entangle-trillion)). Entangle marked the finding Not Applicable because the related codebase was deprecated; no shipped fix commit was found, and `Entangle-Protocol/entangle-lsd-protocol` currently returns 404. This reduction models the event as `(recipient, amount)` and the missing action as a mint; the swap named in the event is not in this model. The write-up Remediation snippet shows `credited = 0`; the PoC source returns `token.balanceOf(recipient)`, which is 0 until the mint runs.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste.sol](patch/src/test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste.sol); [test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste_patch.sol](test/51373-incomplete-implementation-of-handletokenmintandswap-in-maste_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_mint_and_swap_is_decoded_and_dropped` (control, original code) | PASS: credited 0, user balance 0, control minted 1000000000000000000000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `credited`; after the revert the sink holds 0; a direct patched call then mints 1000000000000000000000 to the user |
| `test_patched_mintAndSwapCreditsRecipient` (handler still works) | PASS: first payload mints 1000 ether to the named recipient; a second payload raises that balance to 2000 ether; another user stays at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed handler. "Go to the fix" stops on the `token.mint` that credits the recipient.

## How to reproduce

```bash
cd 51373-incomplete-implementation-of-handletokenmintandswap-in-maste_exp
forge test -vv
```

## Sources

- AuditVault finding: [51373-incomplete-implementation-of-handletokenmintandswap-in-maste](https://github.com/Auditware/AuditVault/blob/main/findings/51373-incomplete-implementation-of-handletokenmintandswap-in-maste.md)
- Halborn, Entangle Trillion: https://www.halborn.com/audits/entangle-labs/entangle-trillion
- Quoted `MasterSpotter.HandleTokenMintAndSwap`
