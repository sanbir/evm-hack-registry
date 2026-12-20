# Berachain: the first post-genesis deposit overwrites a genesis validator and locks 1 ETH

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 ETH locked; genesis index 0 is replaced and no new index is allocated |
| **Vulnerable contract** | `DepositStore.enqueue` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | depositCount starts at 0 while genesis already occupies index 0 |

## TL;DR

Genesis already occupies deposit index 0, but `depositCount` starts at 0. `deposit` pulls 1 ETH and `enqueue` writes the new pubkey at that index. The genesis record is replaced. `depositCount` advances to 1, which equals `genesisCount`, so the beacon does not see a new validator. There is no withdraw function.

## The vulnerable code

```solidity
function enqueue(uint256 index, bytes32 pubkey, uint256 amount) external {
    deposits[index] = Deposit(pubkey, amount, true);
}

function deposit(bytes32 pubkey, uint256 amount) external {
    ethToken.transferFrom(msg.sender, address(this), amount);
    store.enqueue(depositCount, pubkey, amount);
    depositCount += 1;
}
```

Seed `depositCount` from `genesisCount`, or reject an index below `genesisCount`.

## Root cause

The live counter and the genesis map share an index space, and the live counter is not initialized from genesis.

## Preconditions

- Index 0 holds a genesis pubkey and a 32 ETH accounting amount. `genesisCount` is 1.
- `depositCount` is still 0. The depositor has 1 ETH.

## Attack walkthrough

1. The depositor sends 1 ETH and a new pubkey.
2. The deposit contract pulls the ETH.
3. `enqueue` overwrites index 0 with the new pubkey.
4. The stored key is the new key. `depositCount` reads back as 1, equal to `genesisCount`. The 1 ETH is still in the deposit contract.

## Diagrams

```mermaid
flowchart TD
    A["Genesis occupies index 0"] --> B["depositCount is still 0"]
    B --> C["Deposit pulls 1 ETH"]
    C --> D["enqueue writes the new pubkey at index 0"]
    D --> E["No new index is allocated and the 1 ETH stays locked"]
```

## Impact

The first post-genesis deposit replaces a genesis validator and cannot be withdrawn. This run locks 1 ETH.

## Fix

**Seed depositCount from the genesis deposit count.** `deposit` now raises `depositCount` to `genesisCount` before it enqueues. The first post-genesis deposit is stored at the next free index. Storage layout and the external interface are unchanged. This is the genesis initialization Berachain shipped: [mainnet genesis in 3ae16e4b](https://github.com/berachain/beacon-kit/commit/3ae16e4b180a2974f6d032e9223890ca17d2e43b) writes `depositCount` to 39 for 39 genesis deposits, and local networks later run [`set-deposit-storage`](https://github.com/berachain/beacon-kit/pull/2402).

```diff
     function deposit(bytes32 pubkey, uint256 amount) external {
         ethToken.transferFrom(msg.sender, address(this), amount);
+        // FIX: genesis already occupies indexes 0..genesisCount-1, so the live
+        // counter must start at genesisCount before the first post-genesis deposit.
+        uint256 genesisCount = store.genesisCount();
+        if (depositCount < genesisCount) depositCount = genesisCount;
         store.enqueue(depositCount, pubkey, amount);
         depositCount += 1;
     }
```

**Why it stops the exploit.** Genesis already occupies index 0, so `genesisCount` is 1 while `depositCount` is still 0. The patched `deposit` writes `depositCount = 1`, then `enqueue` stores `NEWKEY` at index 1. `deposits(0)` still returns the genesis pubkey, `run()` reverts on `require(pubkey == NEWKEY, "not overwritten")`, and the 1 ETH transfer is rolled back. An honest depositor can still deposit after genesis: the first live key lands at index 1, the second at index 2, and `depositCount` reads 3.

**Provenance.** Cantina recommended setting the Deposit contract's `depositCount` to the next expected index at genesis, and recorded the finding as fixed in commit `3ae16e4b`. That commit's 80094 `eth-genesis.json` writes deposit-contract slot 0 to `0x27` (39). `DepositContract.deposit()` itself was not changed. This PoC seeds genesis after the vault is constructed, so the patched `deposit` applies the same rule on the first live deposit.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha.sol](patch/src/test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha.sol); [test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_patch.sol](test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_patch.sol) runs the same `Exploit` against it.

```bash
cd 53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_first_deposit_overwrites_genesis` (control, original code) | PASS: index 0 holds `NEWKEY` and 1 ETH; `depositCount` is 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not overwritten`; genesis index 0 is unchanged and the vault holds 0 ETH |
| `test_patched_depositAllocatesNextIndex` (functionality) | PASS: two honest deposits after genesis occupy indexes 1 and 2; genesis remains at index 0; `depositCount` is 3 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed deposit contract. "Go to the fix" stops on the `depositCount = genesisCount` write that now runs before enqueue.

## How to reproduce

```bash
cd 53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_berachain_january2025.pdf
