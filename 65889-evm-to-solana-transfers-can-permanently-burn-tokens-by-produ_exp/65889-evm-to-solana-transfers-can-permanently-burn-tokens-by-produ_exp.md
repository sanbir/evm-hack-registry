# Securitize: bridging one wei past u64 burns the tokens and Solana mints nothing

> **Vulnerability classes:** `vuln/bridge/missing-validation` · `vuln/data/wrong-encoding`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ.md -->
<!-- date: 2026-04 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | `type(uint64).max + 1` DS tokens burned. Solana mints 0 |
| **Vulnerable contract** | `SecuritizeBridge._bridgeDSTokensInternal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the bridging user) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | uint256 payload value is burned before the Solana u64 decoder can reject it |

## TL;DR

The EVM bridge abi-encodes `_value` as a `uint256`, publishes the Wormhole payload, and then burns that amount. Solana decodes the same field with `u64::try_from`. `type(uint64).max + 1` passes every EVM check and fails the Solana narrowing, so `executeVaa` returns false and `minted` stays 0. The burn sink holds `18446744073709551616` tokens. The user's balance is 0. A value of 1000, which fits in a `u64`, is burned and minted.

## Background

Cyfrin's 30 April 2026 Securitize Solana Bridge review, reported by JesJupyter. `SecuritizeBridge._bridgeDSTokensInternal` builds the payload with `abi.encode` and burns `_dsToken` afterwards. The Solana program in `payload.rs` narrows `value` to `u64` and rejects the VAA when that fails. Securitize acknowledged the value cap: the EVM side will reject amounts above `type(uint64).max` before the burn when the destination is Solana.

## The vulnerable code

```solidity
bytes memory encoded = _encodePayload(
    _targetChain, _value, bytes32(uint256(uint160(msg.sender))), _destinationAddress, detail
);
uint64 sequence = wormholeCore.publishMessage(0, encoded, 1);
dsToken.burn(msg.sender, _value, BRIDGE_REASON); // @> VULN: burn runs even when Solana cannot decode _value
```

`_encodePayload` writes `_value` with `abi.encode`, which is 32 bytes. The Solana side of this reduction is the check the report quotes:

```solidity
if (value > type(uint64).max) return false;
```

Cap the amount before `publishMessage` and before `burn`:

```diff
+ if (_value > type(uint64).max) revert();
  uint64 sequence = wormholeCore.publishMessage(0, encoded, 1);
  dsToken.burn(msg.sender, _value, BRIDGE_REASON);
```

## Root cause

The source chain accepts a wider integer than the destination chain can decode, and it burns on the source before the destination has accepted the payload. The VAA can be valid as a Wormhole message and still be permanently unexecutable on Solana. Retrying does not change the encoded integer.

## Preconditions

- The user holds at least `type(uint64).max + 1` DS tokens. That amount is `18446744073709551616`.
- The target chain is the Solana id whose decoder narrows `value` to `u64`.
- No EVM check caps `_value` at `type(uint64).max` before the burn.

## Attack walkthrough

1. The user calls `bridgeDSTokensToAddress` with `_value = type(uint64).max + 1`.
2. `_encodePayload` abi-encodes that `uint256`. `publishMessage` stores the payload and returns sequence 1.
3. `burn` subtracts the full amount from the user and credits the burn sink.
4. `executeVaa` decodes the payload. `value > type(uint64).max`, so it returns false and does not add to `minted`.
5. The user's balance is 0. `minted` is 0. The sink holds the full amount.
6. The control bridges 1000 instead. The decoder accepts it and `minted` becomes 1000.

## Diagrams

```mermaid
flowchart TD
    A["User bridges type uint64 max plus 1 DS tokens"] --> B["abi.encode writes the value as a uint256"]
    B --> C["Wormhole publishMessage stores the payload"]
    C --> D["VULN the bridge burns the full amount on EVM"]
    D --> E["Solana u64 try_from rejects the value"]
    E --> F["minted stays 0 and the burn sink holds the tokens"]
```

## Impact

The user loses `type(uint64).max + 1` DS tokens. Solana mints nothing, and the same payload will fail the decoder on every retry. The burn is final. A transfer of 1000, inside the `u64` range, is burned on EVM and minted on the Solana model, which is the path the cap is meant to keep.

## Remediation

Before publishing or burning, reject `_value` above `type(uint64).max` when the destination is Solana. Securitize acknowledged that cap. The same rule applies to attribute widths and to the 1024-byte payload limit; this run demonstrates the value-overflow path from the report.

## Fix

**Cap Solana-bound bridge amounts at type(uint64).max before publishing and burning.**
`_bridgeDSTokensInternal` gets one `require`: when the target is Wormhole chain 1 (Solana),
`_value` must fit in a `u64`. The check runs before the payload is encoded, before
`publishMessage` and before `burn`. Storage layout, the external interface and the other chains'
path are unchanged.

```diff
         investorId = detail.investorId;
+        require(_targetChain != 1 || _value <= type(uint64).max, "value exceeds Solana u64"); // FIX: Wormhole chain 1 = Solana
         bytes memory encoded = _encodePayload(
             _targetChain, _value, bytes32(uint256(uint160(msg.sender))), _destinationAddress, detail
         );
         uint64 sequence = wormholeCore.publishMessage(0, encoded, 1);
         require(sequence == 1, "published");
-        dsToken.burn(msg.sender, _value, BRIDGE_REASON); // @> VULN: burn runs even when Solana cannot decode _value
-        // FIX: if (_targetChain == SOLANA && _value > type(uint64).max) revert();
+        dsToken.burn(msg.sender, _value, BRIDGE_REASON); // only reached once the u64 cap above has passed
     }
```

**Why it stops the exploit.** The attack bridges `type(uint64).max + 1` to chain 1, a value
Solana's `u64::try_from` rejects. With the cap the bridge call reverts with
`value exceeds Solana u64` before anything is published or burned. The user keeps all
18446744073709551616 DS, the burn sink holds 0 and no Wormhole message exists. Amounts up to and
including `type(uint64).max` still bridge and mint.

**Provenance.** This is Cyfrin's recommendation 1, which Securitize acknowledged: cap the value
to `type(uint64).max` on the EVM bridge when the destination is Solana, before the burn
([Cyfrin report](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports/2026-04-30-cyfrin-securitize-solana-bridge-v2.1.pdf)).
No fix commit is public, so the code is ours. Securitize also committed to a 1024-byte payload cap
(recommendation 3) and declined separate attribute-width checks (recommendation 2). Those cover
other inputs than this PoC's value overflow and are not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ.sol](patch/src/test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ.sol);
[test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ_patch.sol](test/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_u64_overflow_burns_with_no_solana_mint` (control, original code) | PASS: 18446744073709551616 DS burned, Solana rejects the payload, 0 minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `value exceeds Solana u64`; user keeps 18446744073709551616 DS, 0 burned, no message published |
| `test_patched_smallTransferStillBridges` (functionality) | PASS: 1000 DS burned on EVM and 1000 minted on Solana |
| `test_patched_u64MaxStillBridges` (boundary) | PASS: exactly `type(uint64).max` is burned and minted in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `require` that now reverts.

## How to reproduce

```bash
cd 65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ_exp
forge test -vv
```

`test_exploit_u64_overflow_burns_with_no_solana_mint` asserts the decoder rejects, `minted` is 0, and the sink holds `type(uint64).max + 1`. `test_control_value_inside_u64_mints_on_solana` asserts a 1000-token bridge mints 1000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65889-evm-to-solana-transfers-can-permanently-burn-tokens-by-produ.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-04-30-cyfrin-securitize-solana-bridge-v2.1.md
- Vulnerable lines: `_bridgeDSTokensInternal`, `_encodePayload`, and the Solana `u64::try_from` snippet quoted in that report. The finding does not name an audited commit.
