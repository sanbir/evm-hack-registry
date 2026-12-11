# Notional Leveraged Vaults (Kelp) — a dust withdrawal request permanently freezes the real one

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/hardcoded-index · vuln/access-control/permissionless-griefing

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_exp.sol](test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.md -->
<!-- date: 2024-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can permanently freeze a Kelp withdrawal from a Notional leveraged vault by requesting a dust withdrawal on the same holder address before the real withdrawal request is submitted |
| **Protocol** | [Notional](https://notional.finance) Leveraged Vaults — Pendle PT and Vault Incentives (Kelp/rsETH staking integration) |
| **Vulnerable code** | `KelpCooldownHolder._finalizeCooldown` — hardcoded index-0 lookup |
| **Bug class** | Hardcoded index into a permissionlessly-appendable list |
| **Finding** | Sherlock — 2024-06-leveraged-vaults · H-13 · reporters **BiasedMerc, lemonmon, xiaoming90** |
| **Report** | [github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/105](https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/105) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.md) |
| **Status** | Audit finding — caught in review, confirmed and escalated to High by the Sherlock judges (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The real
`KelpCooldownHolder` unwinds rsETH → stETH via Kelp's `WithdrawManager`, then stETH
→ ETH via Lido's withdrawal queue, in a two-step (`triggerExtraStep` +
`_finalizeCooldown`) process. The PoC keeps the blamed index-0 logic verbatim and
reduces the Lido withdrawal queue and the two-step trigger to the minimum needed
to make the permanent-loss harm measurable.

---

## TL;DR

1. `KelpCooldownHolder._finalizeCooldown()` always looks at **index 0** of
   `LidoWithdraw.getWithdrawalRequests(address(this))` to decide what's finalized
   and what to claim.
2. Lido's `requestWithdrawals` is **completely permissionless** — anyone can
   submit a withdrawal request naming any address (including a holder's) as the
   owner, with any amount, including dust.
3. If an adversary requests a dust withdrawal for the holder **before**
   `triggerExtraStep()` submits the holder's real, large withdrawal, the dust
   request lands at index 0 and the real one lands at index 1+.
4. `_finalizeCooldown()` only ever inspects index 0: it waits for the dust to
   finalize (which it will — it's a legitimate tiny withdrawal), claims it, and
   reports success.
5. The vault's withdraw-request bookkeeping is one-shot — once `finalizeCooldown`
   reports success it is torn down. The real, large withdrawal is now finalized on
   Lido's side but **permanently unclaimed** — there is no path left to recover it.

---

## The vulnerable code

From `Kelp.sol#L88-L106`:

```solidity
    function _finalizeCooldown() internal override returns (uint256 tokensClaimed, bool finalized) {
        if (!triggered) {
            return (0, false);
        }

        uint256[] memory requestIds = LidoWithdraw.getWithdrawalRequests(address(this));
        ILidoWithdraw.WithdrawalRequestStatus[] memory withdrawsStatus = LidoWithdraw.getWithdrawalStatus(requestIds);

❌      if (!withdrawsStatus[0].isFinalized) {
            return (0, false);
        }

❌      LidoWithdraw.claimWithdrawal(requestIds[0]);

        tokensClaimed = address(this).balance;
        (bool sent,) = vault.call{value: tokensClaimed}("");
        require(sent);
        finalized = true;
    }
```

`requestIds` can contain more than one entry the moment ANY third party calls
`LidoWithdraw.requestWithdrawals(amounts, holderAddress)` — a permissionless
function on Lido's own withdrawal queue (`Kelp.sol#L83`, the same call
`triggerExtraStep` itself makes for the real amount). `_finalizeCooldown` never
checks which entry corresponds to the real, holder-initiated request.

---

## Root cause

The code implicitly assumes the holder's withdrawal-request list on Lido has
exactly one entry — the one it itself created via `triggerExtraStep`. That
assumption is false the moment a third party (accidentally or maliciously) also
requests a withdrawal naming the same holder address, since Lido's queue is
append-only and globally permissionless.

## Preconditions

- The attacker can identify a `KelpCooldownHolder` clone's address before
  `triggerExtraStep()` is called for it (holder addresses are deterministic clones
  and/or observable on-chain once created).
- The attacker holds a dust amount of stETH (or can source it cheaply) to spend on
  the griefing request.

No special privilege is required — this works against any Kelp withdrawal in the
window between the holder starting its cooldown and `triggerExtraStep` being
called.

## Attack walkthrough

1. A user's position is unwound and a `KelpCooldownHolder` begins its cooldown.
2. Before anyone calls `triggerExtraStep()` for this holder, the adversary calls
   `LidoWithdraw.requestWithdrawals` with a dust amount of stETH, naming the
   holder's address as the request owner. This request gets index 0.
3. `triggerExtraStep()` is eventually called and submits the holder's real, large
   withdrawal request — it gets index 1 (or later).
4. Lido processes its queue; both requests eventually finalize.
5. The vault calls `_finalizeCooldown()`. It reads index 0 (the dust request),
   sees it's finalized, claims it, and reports `finalized = true`.
6. The vault's withdraw-request bookkeeping for this holder is now closed out. The
   real, large withdrawal sits finalized-but-unclaimed on Lido forever — there is
   no user-facing path left to claim it.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Adversary
    participant Holder as KelpCooldownHolder
    participant Lido as LidoWithdraw queue
    participant Vault

    Adversary->>Lido: requestWithdrawals(dust, holder) -- index 0
    Note over Lido: Permissionless -- anyone can name the holder as owner

    Vault->>Holder: triggerExtraStep()
    Holder->>Lido: requestWithdrawals(realAmount, holder) -- index 1

    Note over Lido: Both requests finalize

    Vault->>Holder: finalizeCooldown()
    Note over Holder: VULN: always reads index 0
    Holder->>Lido: claimWithdrawal(index 0) -- the DUST request
    Holder-->>Vault: finalized #61; true, tokensClaimed #61; dust only

    Note over Lido,Vault: Real withdrawal stays finalized but unclaimed --#10;permanently frozen, no retry path
```

---

## Impact

- **Permanent fund freeze**: the real, large withdrawal is stuck on Lido forever —
  finalized but never claimable, since the vault's bookkeeping already reports
  the withdrawal as complete.
- **Trivial, cheap griefing**: any third party can trigger this for the cost of a
  dust stETH request, against any Kelp holder they can identify in time.
- **Collateral mis-valuation risk**: if the vault's accounting treats a
  "finalized" withdrawal as recoverable value, positions built on top of it can
  be mis-valued, compounding the direct loss with downstream liquidation risk.

## Remediation

Claim every finalized request belonging to the holder (or, better, record and use
the specific `requestId` returned by `triggerExtraStep`'s call to
`requestWithdrawals`, instead of trusting index 0):

```diff
     function _finalizeCooldown() internal override returns (uint256 tokensClaimed, bool finalized) {
         if (!triggered) {
             return (0, false);
         }

         uint256[] memory requestIds = LidoWithdraw.getWithdrawalRequests(address(this));
         ILidoWithdraw.WithdrawalRequestStatus[] memory withdrawsStatus = LidoWithdraw.getWithdrawalStatus(requestIds);

-        if (!withdrawsStatus[0].isFinalized) {
-            return (0, false);
-        }
-
-        LidoWithdraw.claimWithdrawal(requestIds[0]);
+        for (uint256 i = 0; i < requestIds.length; i++) {
+            if (!withdrawsStatus[i].isFinalized) return (0, false);
+            LidoWithdraw.claimWithdrawal(requestIds[i]);
+        }
```

## Fix

**Record the holder's own Lido request id and claim only that request.** `triggerExtraStep()`
stores the id that `lido.requestWithdrawals()` returns in a new `requestId` variable, and
`finalizeCooldown()` checks and claims that request instead of index 0 of
`getWithdrawalRequests(holder)`. The new variable is appended after the last existing one; the
constructor and the external functions are unchanged (`requestId` adds a public getter).

```diff
     MockLidoWithdraw public lido;
     bool public triggered;
     address public vault;
+    uint256 public requestId; // FIX: the Lido request triggerExtraStep() created for this holder
 
     constructor(address _vault, MockLidoWithdraw _lido) {
         vault = _vault;
     /// submits the holder's REAL withdrawal request to the Lido queue.
     function triggerExtraStep(uint256 stETHAmount) external {
         require(!triggered, "already triggered");
-        lido.requestWithdrawals(stETHAmount, address(this));
+        requestId = lido.requestWithdrawals(stETHAmount, address(this)); // FIX: remember which request is ours
         triggered = true;
     }
 
             return (0, false);
         }
 
-        uint256[] memory requestIds = lido.getWithdrawalRequests(address(this));
+        // ============ FIXED LINES (were Kelp.sol#L93-L100, hardcoded index 0) ============
 
-        // ============ VULNERABLE LINES (verbatim logic, Kelp.sol#L93-L100) ============
-        (, bool isFinalized0,) = lido.statuses(requestIds[0]);
-        // @> VULN: hardcoded index 0. If any OTHER withdrawal request exists for this
-        //          holder (e.g. an adversary's dust request placed before
-        //          triggerExtraStep), it occupies index 0 and the REAL request at
-        //          index 1+ is never looked at again.
+        (, bool isFinalized0,) = lido.statuses(requestId); // FIX: the stored request, not requestIds[0]
+        // FIX: lido.getWithdrawalRequests(address(this)) is no longer read: anyone can
+        //      append requests to that list (e.g. a dust request placed before
+        //      triggerExtraStep), so its index 0 need not be this holder's withdrawal.
+        //      requestId is the request triggerExtraStep() itself created.
         if (!isFinalized0) {
             return (0, false);
         }
 
-        lido.claimWithdrawal(requestIds[0]);
-        // FIX: claim ALL of this holder's finalized requests, or track and claim
-        //      the SPECIFIC requestId recorded when triggerExtraStep() was called.
+        lido.claimWithdrawal(requestId); // FIX: claim exactly that request
+        // A request someone else opened for this holder no longer stands in for the
+        // real one: it is never checked, and claiming it is not required.
         // ================================================================================
 
         tokensClaimed = address(this).balance;
```

**Why it stops the exploit.** The attack relies on the dust request (id 1, 100 wei) taking index 0
of the holder's request list, so that the holder checks and claims it instead of the real 10 ETH
request (id 2). With the fix the holder never reads that list: it checks and claims request 2,
which it recorded itself. `finalizeCooldown()` claims 10 ETH and pays all of it to the vault; the
dust request is left untouched. The exploit's own check that only the dust was claimed
(`require(tokensClaimed == 100, ...)`) then fails and the whole run reverts, so no withdrawal is
left finalized-but-unclaimed. While the real request is still pending, a finalized dust request no
longer makes `finalizeCooldown()` report success.

**Provenance.** The finding's second recommendation: store the request id in `triggerExtraStep`
and claim only that request in the finalize step. Its first option, claiming every request of the
holder (the loop in the Remediation section above), lets an adversary keep adding dust requests to
that list, as the finding itself points out. Notional's own fix, which Sherlock linked for this issue
([leveraged-vaults PR #92](https://github.com/notional-finance/leveraged-vaults/pull/92), commit
`5b992da` "remove stETH withdraws from Kelp in favor of ETH withdraws"), went further: it removed
the stETH-to-ETH Lido step entirely and withdraws ETH directly from Kelp's `WithdrawManager`. This
reduction models only the Lido step, so that change cannot be applied here. (GitHub shows PR #92
as closed rather than merged; the sponsor's comment on the issue describes the same switch to
direct ETH withdrawals.)

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.sol](patch/src/test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.sol);
[test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_patch.sol](test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_dustRequestFreezesTheRealWithdrawal` (control, original code) | PASS: only the 100-wei dust request is claimed; the real 10 ETH request stays finalized but unclaimed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "harm not demonstrated: only the dust amount should have been claimed"; replayed step by step, the holder records request 2, claims 10 ETH for the vault and ignores the dust request |
| `test_patched_waitsForItsOwnRequest` (functionality) | PASS: with only the dust request finalized, `finalizeCooldown()` returns `(0, false)`; once the real request finalizes it claims 10 ETH |
| `test_patched_honestWithdrawalClaimed` (functionality) | PASS: no third-party request; the real 10 ETH withdrawal is claimed in full, as on the original code |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed holder. "Go to the fix" stops on the status check that now reads the
holder's own request instead of index 0.

## How to reproduce

```bash
export PATH="$HOME/.foundry/bin:$PATH"
cd 35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_exp
forge test -vvv
```

Both tests pass: the main PoC front-runs `triggerExtraStep` with a dust request,
finalizes both requests, and asserts `finalizeCooldown()` reports success while
only having claimed the dust — with the real 10 ETH withdrawal left finalized but
permanently unclaimed. The control test shows that with no adversary interference,
the real withdrawal correctly lands at index 0 and is claimed in full — isolating
the bug to the hardcoded index.

---

## Sources

- AuditVault finding: [35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.md](https://github.com/Auditware/AuditVault/blob/main/findings/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.md)
- Original report: [github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/105](https://github.com/sherlock-audit/2024-06-leveraged-vaults-judging/issues/105)
- Reduced source: [github.com/sherlock-audit/2024-06-leveraged-vaults](https://github.com/sherlock-audit/2024-06-leveraged-vaults) — `leveraged-vaults/contracts/vaults/staking/protocols/Kelp.sol#L72-L106`

**Taxonomy (AuditVault):** `genome/frozen-funds` · `genome/variant` · `genome/locked-funds` · `genome/dos-resistance` · `genome/liquidation-underwater` · `sector/lending` · `sector/liquid-staking` · `sector/staking` · `severity/high`
