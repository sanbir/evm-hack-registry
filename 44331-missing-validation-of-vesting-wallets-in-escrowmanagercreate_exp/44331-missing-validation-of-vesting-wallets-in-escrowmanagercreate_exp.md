# EYWA — `createLock` credits a poisoned vesting wallet that never sends its tokens

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/access-control/broken-logic · vuln/input-validation/missing

> **Reproduction:** self-contained Foundry PoC, no fork and no cheatcodes in the exploit. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.md -->
<!-- date: 2024-11 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1000 EYWA stays in an attacker wallet while a lock is credited 2000 EYWA and the escrow receives 0 |
| **Protocol** | EYWA DAO `EscrowManager` |
| **Vulnerable code** | `EscrowManager.createLock` credits `EYWA.balanceOf(wallet)` without a factory check |
| **Bug class** | Missing vesting-wallet validation |
| **Finding** | MixBytes — EYWA DAO audit · #44331 |
| **Report** | [EYWA DAO Security Audit Report](https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#1-missing-validation-of-vesting-wallets-in-escrowmanagercreatelock) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.md) |
| **Audited commit** | `eywa-dao@29465033f28c8d3f09cbc6722e08e44f443bd3b2` `contracts/EscrowManager.sol` |
| **Compiler** | solc 0.8.27, cancun, via_ir |

## TL;DR

`createLock` accepts any contract whose `beneficiary()` is the caller. It adds that contract's EYWA balance to the new lock, then calls `transfer()`. A poisoned wallet implements `transfer()` as a no-op. Passing the same wallet twice credits 2000 EYWA while the escrow balance stays 0 and the attacker still holds the original 1000 EYWA.

## The vulnerable code

```solidity
function createLock(
    uint256 lockDuration_,
    address recipient_,
    address[] calldata vestingWallets_
) external {
    // ...
    for (uint256 i = 0; i < vestingWallets_.length; ++i) {
        m_vestingWallet = IVestingWallet(vestingWallets_[i]);
        // Only beneficiary is checked, but not the wallet address itself
        if (m_vestingWallet.beneficiary() != msg.sender) {
            revert InvalidBeneficiary();
        }
        // @> VULN: no factory/whitelist check; balance is credited even when transfer() moves nothing
        m_lockAmount += EYWA.balanceOf(address(m_vestingWallet));
        // FIX: if (!factoryValid[address(m_vestingWallet)]) revert InvalidVestingWallet();
        m_vestingWallet.transfer(address(this));
    }
}
```

## Root cause

The lock amount is the sum of `EYWA.balanceOf` reads. The wallet address is not checked against the vesting factory, and the code never checks that `transfer()` actually moved tokens. A wallet the attacker deployed can report the attacker as beneficiary, sit on a real EYWA balance, and ignore `transfer()`. Listing it twice adds the same balance twice.

## Preconditions

The caller must be the `beneficiary()` returned by the wallet. That is the only check. No role beyond a normal locker is required. The poisoned wallet is deployed by the attacker in the same transaction batch as the lock.

## Attack walkthrough

1. Mint 1000 EYWA (`1000000000000000000000`) into the poisoned wallet.
2. Call `createLock` with that wallet twice.
3. Each pass adds 1000 EYWA to `m_lockAmount` and calls `transfer()`, which does not move tokens.
4. The escrow records `lastLock = 2000 EYWA` (`2000000000000000000000`). Its EYWA balance is 0. The attacker wallet still holds 1000 EYWA.

An honest wallet whose `transfer()` actually sends tokens escrows exactly 1000 EYWA and is credited 1000. The factory-checked `createLockFixed` reverts on the poisoned wallet and, for a whitelisted honest wallet, escrows 1000 EYWA.

## Diagrams

```mermaid
flowchart TD
    A["Attacker mints 1000 EYWA into a poisoned wallet"] --> B["createLock is called with that wallet twice"]
    B --> C["Only beneficiary equals msg.sender is checked"]
    C --> D["VULN: lock amount adds balanceOf twice"]
    D --> E["transfer does nothing so 1000 EYWA stays in the attacker wallet"]
    E --> F["Escrow records a 2000 EYWA lock and holds 0 EYWA"]
```

## Impact

The attacker keeps 1000 EYWA and receives a lock credited 2000 EYWA. The escrow, which is supposed to custody the locked tokens, holds 0. Voting power and any later reward paid against that lock are unbacked by 2000 EYWA.

## Remediation

Reject any `vestingWallets_` entry that the vesting-wallet factory did not issue, before reading the balance or calling `transfer()`. Do not credit `balanceOf` unless the escrow's token balance increased by that amount.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#1-missing-validation-of-vesting-wallets-in-escrowmanagercreatelock
- Audited source: `eywa-dao@29465033f28c8d3f09cbc6722e08e44f443bd3b2` `contracts/EscrowManager.sol` (audit commit 14.11.2024; fix commit `39fba4bee623a3e60a529416f93d76e73658440d` adds `WALLET_FACTORY.isValidWallet`)

## Fix

**Reject vesting wallets the factory did not issue in createLock.** After the beneficiary check, `createLock` now reverts `InvalidVestingWallet` unless `factoryValid` is set for the wallet. Storage layout and the external interface stay the same. This is the fix EYWA shipped: the verified `EscrowManager` at `0xdCa5d16ac3708658ECc971d3AeE5d5CD6e5E1faD` calls `WALLET_FACTORY.isValidWallet` and reverts `InvalidVestingWallet`. MixBytes records the finding [Fixed in commit 39fba4b](https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#1-missing-validation-of-vesting-wallets-in-escrowmanagercreatelock).

```diff
             if (m_vestingWallet.beneficiary() != msg.sender) {
                 revert InvalidBeneficiary();
             }
-            // @> VULN: no factory/whitelist check; balance is credited even when transfer() moves nothing
+            // FIX: reject any wallet the factory did not issue (WALLET_FACTORY.isValidWallet)
+            if (!factoryValid[vestingWallets_[i]]) {
+                revert InvalidVestingWallet();
+            }
             m_lockAmount += EYWA.balanceOf(address(m_vestingWallet));
-            // FIX: if (!factoryValid[address(m_vestingWallet)]) revert InvalidVestingWallet();
             m_vestingWallet.transfer(address(this));
```

**Why it stops the exploit.** The attack lists a poisoned wallet whose `transfer()` moves nothing, twice, so `createLock` credited 2000 EYWA while the escrow received 0. With the fix the first loop pass sees `factoryValid == false` and reverts `InvalidVestingWallet`. `run()` rolls back, `lastLock` stays 0, and the escrow still holds 0 EYWA. An honest wallet marked factory-valid still locks: `createLock` pulls 1000 EYWA into the escrow and credits 1000.

**Provenance.** MixBytes recommended validating vesting wallets via a whitelist or a factory. EYWA shipped the factory check (`WALLET_FACTORY.isValidWallet`) in the re-audit commit named above. That GitLab commit is not publicly readable; the deployed verified source is the evidence for the exact check. This PoC has no `WalletFactory`, so `factoryValid` stands in for `isValidWallet`, matching the reduction's existing `createLockFixed`. The patched `createLock` reads `factoryValid[vestingWallets_[i]]` rather than `factoryValid[address(m_vestingWallet)]` so the two functions stay distinct under via-IR. `setFactoryValid` remains the PoC's factory helper. The write-up Remediation also asks not to credit `balanceOf` unless the escrow's token balance increased; the shipped code does not add that second check, and the factory check already rejects the poisoned wallet.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.sol](patch/src/test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.sol); [test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate_patch.sol](test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate_patch.sol) runs the same `Exploit` against it.

```bash
cd evm-hack-registry/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_poisoned_wallet_keeps_tokens_and_double_credits_lock` (control, original code) | PASS: attacker wallet keeps 1000 EYWA, escrow receives 0, lock credited 2000 EYWA |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `InvalidVestingWallet`; `lastLock` stays 0 and the escrow holds 0 EYWA |
| `test_patched_honestWalletStillLocks` (functionality) | PASS: a factory-valid honest wallet escrows 1000 EYWA and the lock is credited 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `createLock`. "Go to the fix" stops on the `InvalidVestingWallet` revert.
