# Primev: a second registerAndStake overwrites a BLS key and takes the 10 ether bid

> **Vulnerability classes:** `vuln/logic/missing-check` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Honest provider is not paid. Attacker receives the 10 ether bid locked for that BLS key |
| **Vulnerable contract** | `ProviderRegistry._registerAndStake` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with 0.2 ether |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, optimizer 200 |
| **Bug class** | Mapping write does not reject an occupied BLS key |

## TL;DR

`_registerAndStake` writes `blockBuilderBLSKeyToAddress[key] = provider` for every 48-byte key. It does not revert when that key is already mapped. The honest provider registers first. The attacker registers the same key. `recordL1Block` reads the mapping and names the attacker as the winner. `openCommitment` pays the 10 ether escrow to the attacker. The honest provider's open reverts.

## Background

Cantina's Primev competition, October 2024, reported by amaron. The new `blockBuilderBLSKeyToAddress` mapping was added so `BlockTracker.recordL1Block` could resolve a block winner from a BLS key. The write has no occupancy check. The report's first attack path is a second registrant taking the winner slot so the original provider cannot open the commitment.

## The vulnerable code

```solidity
require(key.length == 48, "len");
blockBuilderBLSKeyToAddress[key] = provider; // @> VULN: an existing BLS key is overwritten
```

The report's fix is to revert when the key is already populated.

```diff
- blockBuilderBLSKeyToAddress[key] = provider;
+ require(blockBuilderBLSKeyToAddress[key] == address(0), "key taken");
+ blockBuilderBLSKeyToAddress[key] = provider;
```

## Root cause

Registration is unique per provider address, not per BLS key. Two providers can pass the same 48 bytes. The later write wins, and the oracle trusts the mapping.

## Preconditions

- An honest provider has staked `minStake` (0.1 ether) on a 48-byte key.
- A bid is escrowed against the block that key will win.
- The attacker can stake another 0.1 ether and register a different address with that key before `recordL1Block`.

## Attack walkthrough

1. Honest provider registers the key and stakes 0.1 ether.
2. Bidder locks 10 ether on block 1.
3. Attacker calls `registerAndStake` with the same key.
4. Oracle records the winner. The mapping returns the attacker.
5. Honest provider's `openCommitment` reverts.
6. Attacker opens the commitment and receives 10 ether.

## Diagrams

```mermaid
flowchart TD
    A["Honest provider stakes the BLS key"] --> B["Bidder locks 10 ether"]
    B --> C["VULN: second registerAndStake overwrites the key"]
    C --> D["recordL1Block names the attacker"]
    D --> E["Honest openCommitment reverts"]
    E --> F["10 ether is paid to the attacker"]
```

## Impact

The honest provider's bid-token balance stays 0. The attacker holds 10 ether. The key now resolves to the attacker, so any later reward or slash aimed at that key hits the wrong account. The report rates this high because the original provider loses the payment and the bidder's escrow goes to someone who did not build the block.

## Remediation

Revert in `_registerAndStake` when `blockBuilderBLSKeyToAddress[key]` is already non-zero. The report notes a front-run of the honest registration remains a separate discussion.

## Fix

**Reject a BLS key that is already mapped to a provider.** `_registerAndStake` now requires
`blockBuilderBLSKeyToAddress[key] == address(0)` before it stores each key, so a key can be
claimed only once. Nothing else changes: same storage layout, same `registerAndStake(bytes[])`
interface, and `providerRegistered` is still checked per address.

```diff
         for (uint256 i = 0; i < numKeys; ++i) {
             bytes memory key = blsPublicKeys[i];
             require(key.length == 48, "len");
-            blockBuilderBLSKeyToAddress[key] = provider; // @> VULN: an existing BLS key is overwritten
+            require(blockBuilderBLSKeyToAddress[key] == address(0), "key taken"); // FIX: a mapped BLS key cannot be claimed again
+            blockBuilderBLSKeyToAddress[key] = provider;
         }
```

**Why it stops the exploit.** The attack needs the second `registerAndStake` to replace the honest
provider in `blockBuilderBLSKeyToAddress`, so that `recordL1Block` names the attacker as the
winner of block 1. With the fix that call finds the key already mapped and reverts with
`key taken`. The revert unwinds the whole `run()`: no winner is recorded for the attacker, the
attacker is not registered and holds 0 of the 10 ether bid. In the step-by-step flow the key
still names the honest provider, `recordL1Block` records it as the winner and its
`openCommitment` collects the 10 ether.

**Provenance.** The fix is the recommendation of Cantina finding 3.1.1 (amaron): revert if
`blockBuilderBLSKeyToAddress[key]` is already populated. The report records no protocol response
and notes that the check still lets a front-runner copy a pending registration's keys and block
the honest provider. Primev did not ship this check in `_registerAndStake`. It removed the keys
from `registerAndStake` and added `addVerifiedBLSKey`, which accepts a key only with a BLS
signature over the provider's address, checked by the mev-commit chain's `0xf0` precompile
([primev/mev-commit PR #523](https://github.com/primev/mev-commit/pull/523), commit
[33c187a](https://github.com/primev/mev-commit/commit/33c187af305b424176234494d994553f7b9a9bce)).
That proof of possession also closes the front-run, but it needs the precompile and a new
interface, so this patch applies the report's recommendation. Primev later put the same
occupancy check (`BLSKeyAlreadyExists`) on its owner-only `overrideAddBLSKey`
([commit cfb5ee0](https://github.com/primev/mev-commit/commit/cfb5ee0fe3f95c2833b171cc285efe9f2c1a3648)).
The report PDF dates the competition 3 to 8 December 2024, not October 2024 as stated above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre.sol](patch/src/test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre.sol);
[test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre_patch.sol](test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre_patch.sol)
runs the same `Exploit` against it.

```bash
cd 46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_overwrite_pays_bid_to_the_second_registrant` (control, original code) | PASS: honest open blocked, attacker holds 10 ether, `winnerOf(1)` is the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `key taken`; attacker holds 0 bid tokens, no winner recorded, attacker not registered |
| `test_patched_honestWinnerIsPaid` (functionality) | PASS: attacker's copy of the key reverts, the honest provider is the winner and is paid 10 ether |
| `test_patched_distinctKeysRegister` (functionality) | PASS: two providers register three distinct keys, each key maps to its owner |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed registry. "Go to the fix" stops on the new check as the attacker's
registration of the honest provider's key reverts.

## How to reproduce

```bash
cd 46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre_exp
forge test -vv
```

`test_overwrite_pays_bid_to_the_second_registrant` sends 0.2 ether, asserts the honest open was blocked, the attacker received 10 ether, and `winnerOf(1)` is the attacker.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre.md
- Report PDF: https://cdn.cantina.xyz/reports/cantina_competition_private_primev.pdf
- Cantina Primev competition, 1 October 2024 to 22 October 2024: https://cantina.xyz/portfolio/026e6835-510f-4245-a031-e067e6652e4a
- Quoted from `ProviderRegistry._registerAndStake` and `BlockTracker.recordL1Block` in that report. Repo context: https://github.com/primev/mev-commit
