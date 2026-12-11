# Strata Tranches — withdrawal active requests DoS'd by malicious users

> **Vulnerability classes:** griefing · unbounded-loop · missing access control

> **Reproduction:** self-contained Foundry PoC (sample+extrapolate gas). forge-std only.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `platform/cyfrin` · `griefing` · `unbounded-loop` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — victim finalize() OOGs; USDe unstake stuck |
| **Protocol** | Strata Tranches · UnstakeCooldown |
| **Vulnerable code** | `UnstakeCooldown.transfer` pushes to any `to` without ACL |
| **Bug class** | Missing access control + unbounded finalize loop |
| **Finding** | Cyfrin · Strata 2025-10-08 · #63223 |

---

## TL;DR

Anyone can call `transfer(..., victim, 1 wei)` and inflate the victim's request array. `finalize` iterates all entries → OOG after ~35k spam (shown via sample×extrapolate).

## The vulnerable code

```solidity
requestsOf[to].push(...); // @> VULN: no access control
// FIX: ACL + soft/hard request limits
```

## Diagrams

```mermaid
flowchart TD
    A["Attacker spam transfer 1 wei to victim"] --> B["requestsOf victim grows"]
    B --> C["finalize iterates all"]
    C --> D{"gas greater than block limit?"}
    D -->|yes| E["DoS: funds stuck"]
```

## Impact

Victim cannot complete USDe unstake while spam requests remain.

## Fix

**Cap each receiver's cooldown queue and limit what others can add to it.** `UnstakeCooldown.transfer`
now checks the receiver's queue before taking a request: an account other than the receiver can
only add requests while the receiver has fewer than 40, and once the receiver has 70 requests any
further one is merged into the last slot. Only `transfer` changes (plus two constants); the storage
layout and the external interface are the same. These are the limits Strata shipped
([commit da327dc](https://github.com/Strata-Money/contracts-tranches/commit/da327dcef2eb95e35e066a01d0cfec9b16f1f4d1)).

```diff
+    /// @dev Strata fix: a receiver holds at most MAX_ACTIVE_REQUEST_SLOTS requests;
+    /// others (from != to) may only fill the first PUBLIC_REQUEST_SLOTS_CAP of them.
+    uint256 internal constant MAX_ACTIVE_REQUEST_SLOTS = 70;
+    uint256 internal constant PUBLIC_REQUEST_SLOTS_CAP = 40;
+
     constructor(MockERC20 t) {
         token = t;
     }
 
-    /// @notice Anyone can call; `to` receives the request — no access control.
+    /// @notice Anyone can call; `to` receives the request — the request queue per receiver is capped.
     function transfer(address /*token_*/, address to, uint256 amount) external {
         address from = msg.sender;
+        uint256 count = requestsOf[to].length;
+        // FIX: soft limit for requests created by an account other than the receiver
+        require(from == to || count < PUBLIC_REQUEST_SLOTS_CAP, "ExternalReceiverRequestLimitReached");
         // Pull tokens (strategy/user pays)
         token.transferFrom(from, address(this), amount);
 
         uint64 unlockAt = uint64(block.timestamp + cooldown);
-        // FIX: require(msg.sender == to || approved[to][msg.sender]); soft/hard limits
-        requestsOf[to].push(TRequest(unlockAt, address(uint160(uint256(keccak256(abi.encode(to, requestsOf[to].length))))), amount)); // @> VULN: no access control — anyone pushes requests for any `to`, inflating finalize loop
+        // FIX: hard limit — once the receiver has MAX_ACTIVE_REQUEST_SLOTS requests, extend the last one
+        if (count >= MAX_ACTIVE_REQUEST_SLOTS) {
+            TRequest storage last = requestsOf[to][count - 1];
+            last.amount += amount;
+            last.unlockAt = unlockAt;
+            return;
+        }
+        requestsOf[to].push(TRequest(unlockAt, address(uint160(uint256(keccak256(abi.encode(to, requestsOf[to].length))))), amount));
     }
```

**Why it stops the exploit.** The attack needs the victim's queue to grow without bound, so that
`finalize` has to walk tens of thousands of entries. With the fix, the victim's queue holds the
legitimate 1000 USDe request plus at most 39 one-wei spam requests; the 40th spam call reverts with
`ExternalReceiverRequestLimitReached` and `run()` reverts with it, so the 80-request sample and the
extrapolation to 35,001 entries (about 40.6M gas on the original code) never happen. Replaying the
spam one call at a time, the queue stops at 40 entries and the victim's `finalize` then costs
524,523 gas and pays out 1000 USDe plus the 39 wei. No account other than the receiver can push
the queue past 40, and the receiver's own requests stop adding entries at 70.

**Provenance.** Strata fixed the finding in three commits: ea7371d puts `COOLDOWN_WORKER_ROLE` on
`UnstakeCooldown.transfer` and `ERC20Cooldown.transfer`, da327dc adds the two limits (40 for
requests whose initiating account is not the receiver, 70 overall, after which requests extend the
last one), and 9b5ac62 adjusts `ERC20Cooldown` only. The patch applies the two limits from da327dc
to this PoC's reduced `UnstakeCooldown`, treating the caller as the initiating account (in Strata
the CDO passes the share owner as `initialFrom`). The worker role is left out: in this
self-contained model the `Exploit` deploys the cooldown and is its only caller, so a role held by
the deployer would not change the run. In Strata the role stops callers from bypassing the CDO and
its `initialFrom`. Also left out is da327dc's merge of requests created in the same block, a gas
saving that is not needed to bound the queue. Cyfrin recommended a minimum withdrawal amount and
a permission for who may request on a user's behalf, plus access control on `transfer`; Strata
shipped the access control and the request limits instead of the minimum amount and permission.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali.sol](patch/src/test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali.sol);
[test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali_patch.sol](test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 81 requests for the victim; `finalize` costs 94,120 gas, about 1,161 per request, extrapolated to 40.6M gas for 35,001 requests (over the 30M block limit) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ExternalReceiverRequestLimitReached`, no request or token moved; replayed call by call, 39 of 80 spam requests are accepted, the queue stops at 40 and `finalize` (524,523 gas) pays the victim 1000 USDe + 39 wei |
| `test_patched_selfRequestsMergeAtHardLimitAndFinalize` (honest flows) | PASS: a third party's request is accepted; the receiver's own 100 requests stop adding entries at 70, the last slot holds 32 USDe, and `finalize` returns all 110 USDe |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed cooldown. "Go to the fix" stops on the queue check in `transfer`
that rejects the 40th spam request.

## Sources

- [AuditVault #63223](https://github.com/Auditware/AuditVault/blob/main/findings/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali.md)
- [Cyfrin Strata Tranches v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-08-cyfrin-strata-tranches-v2.0.md)
