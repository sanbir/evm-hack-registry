# collect() trusts an arbitrary DAO contract — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.md -->
<!-- date: 2025-01 -->

**AuditVault finding:** `57871` · `[H-04] Fee Theft via Arbitrary Contract Impersonation in `collect()` Function in `DaosLocker``

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — collect() trusts an arbitrary DAO contract |
| **Protocol** | Daoslive |
| **Finding** | AuditVault #57871 |
| **Report** | [https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The report describes a high-risk bug in the `DaosLocker::collect()` function, which can be exploited by a malicious actor to steal swap fees from legitimate DAOs. This can be done by deploying a fake contract that mimics the original `DaosLive` contract and calling `collect()` using this fake contract. The bug is caused by a lack of authorization checks and contract ownership verification in the affected code. The impact of this bug is that all accumulated swap fees will be drained and the intended ownership model will be bypassed. The recommendation to mitigate this issue is to create a new function inside `DaosLive` and use `msg.sender` instead of taking input for the Dao address. The team has responded that the bug has been fixed.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Take the DAO from msg.sender instead of a caller-supplied address.** `DaosLocker.collect()`
drops its `dao` argument and treats the caller as the DAO, as Shieldify recommended for this
finding: DaosLive gets a function that calls the locker itself, so the locker reads the DAO's
data and its owner from `msg.sender`. The payout line, the storage layout and the rest of
the contract are unchanged.

```diff
-contract DaosLocker { uint256 public fees=1000; address public paidTo; function collect(address dao) external { IDao d=IDao(dao);
-        // @> address token = daosLive.token(); tokenId = daosLive.lpTokenId(); recipient = OwnableUpgradeable(dao).owner()
+contract DaosLocker { uint256 public fees=1000; address public paidTo; function collect() external { IDao d=IDao(msg.sender);
+        // FIX: the DAO is the caller (msg.sender); a caller can no longer name another contract as the DAO
         paidTo=d.owner(); fees=0; } }
```

The patched copy of the PoC's `Exploit` still sends the same `collect(address)` calldata. It
goes through a one-function interface, because the patched locker no longer declares that
function:

```diff
-    function run() external { DaosLocker locker=new DaosLocker(); FakeDao fake=new FakeDao(address(this)); locker.collect(address(fake)); harmed=locker.fees()==0&&locker.paidTo()==address(this); emit Proof(locker.paidTo()); require(harmed,"DAO authenticated"); }
+    function run() external { DaosLocker locker=new DaosLocker(); FakeDao fake=new FakeDao(address(this)); IDaosLockerV1(address(locker)).collect(address(fake)); harmed=locker.fees()==0&&locker.paidTo()==address(this); emit Proof(locker.paidTo()); require(harmed,"DAO authenticated"); }
```

**Why it stops the exploit.** The attack works because the caller chooses which contract the
locker treats as the DAO, and so who `owner()` names as the fee recipient. With the fix there
is no such argument: the attacker's `collect(address(fake))` matches no function, the locker
has no fallback, and the call reverts with empty data. `run()` reverts with it, `fees` stays
1000 and nothing is paid to the attacker.

**Provenance.** The fix is the audit's recommendation. The team answered "Fixed" and the
[report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
lists a fixes-review commit (`f65c39d`), but the `daoslive-sc` repository is not public and no
verified `DaosLocker` source was found, so the shipped code could not be compared. This reduced
model keeps a single fee balance that is not tied to any DAO, so it shows only the part of the fix
it can express: a caller can no longer name another contract as the DAO. In the full `DaosLocker`
the LP position whose fees are collected must also belong to the calling DAO (recorded when the
DAO locked it, not read back from the caller's own `lpTokenId()`); otherwise a fake contract that
calls `collect()` itself could still claim another DAO's position.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.sol](patch/src/test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.sol);
[test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle_patch.sol](test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `collect(address(fake))` zeroes the 1000 in fees and sets `paidTo` to the attacker contract |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; `harmed` false; the same call on a patched locker fails, `fees` stays 1000, `paidTo` stays zero |
| `test_patched_daoCollectsOwnFees` | PASS: a DAO contract calling `collect()` itself gets its fees paid to its owner (`fees` 0) |
| `test_patched_nonDaoCallerCannotCollect` | PASS: an account with no `owner()` calling `collect()` reverts; `fees` stays 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed locker. "Go to the fix" stops where the `collect(address(fake))`
call comes back reverted.

## How to reproduce

```bash
cd evm-hack-registry/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.md)
- [https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
- [Synthetic test](test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md*
