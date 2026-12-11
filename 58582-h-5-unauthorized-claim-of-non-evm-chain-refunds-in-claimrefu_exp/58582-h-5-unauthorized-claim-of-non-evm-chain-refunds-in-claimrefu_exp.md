# DODO Cross-Chain DEX — unauthorized claim of non-EVM chain refunds

> **Vulnerability classes:** vuln/access-control/auth-bypass · vuln/loss-of-funds/direct-drain · vuln/logic/address-encoding

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu_exp.sol](test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `platform/sherlock` · `flashloan-callback-auth` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any caller can claim refunds whose `walletAddress` is not 20 bytes (Bitcoin, Solana, …) |
| **Protocol** | DODO Cross-Chain DEX — GatewayCrossChain / GatewayTransferNative `claimRefund` |
| **Vulnerable code** | `receiver = msg.sender` when `walletAddress.length != 20`, then `require(bots[msg.sender] \|\| msg.sender == receiver)` |
| **Bug class** | Auth bypass for non-EVM refund receivers |
| **Finding** | Sherlock 2025-05-dodo-cross-chain-dex · #58582 · reporter **newspacexyz** (and others) |
| **Report** | [sherlock-audit/2025-05-dodo-cross-chain-dex-judging](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.md) |
| **Status** | Audit finding — fixed in PR 24. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Refunds store a `walletAddress` blob (20 bytes for EVM, longer for BTC/etc.).
2. `claimRefund` only decodes `receiver` when length is exactly 20; otherwise `receiver` stays `msg.sender`.
3. Auth becomes `msg.sender == msg.sender` → always true for non-bot callers.
4. Attacker frontruns bots and steals the refund tokens. Fix: non-EVM path must require `bots[msg.sender]` only (never equate receiver to caller).

---

## The vulnerable code

```solidity
address receiver = msg.sender;
if (refundInfo.walletAddress.length == 20) {
    receiver = address(uint160(bytes20(refundInfo.walletAddress)));
}
// FIX: non-EVM → require(bots[msg.sender]); do not set receiver = msg.sender for auth
require(bots[msg.sender] || msg.sender == receiver, "INVALID_CALLER"); // @> VULN
```

---

## Root cause

The default `receiver = msg.sender` was meant as a convenience for the bot path, but it also collapses the authorization predicate whenever the wallet is not a 20-byte EVM address. Non-EVM refunds therefore have **no** beneficiary check for arbitrary EOAs.

## Preconditions

- A refund exists with `walletAddress.length != 20` (failed Bitcoin/Solana outbound, etc.).
- Contract holds the refund token balance.

## Attack walkthrough

1. Seed refund: 10_000 TOKEN for Bitcoin address `bc1q…` (42 bytes).
2. Attacker (not a bot) calls `claimRefund(externalId)`.
3. `receiver = msg.sender`; require passes; tokens transfer to attacker.
4. Control: 20-byte EVM refund still reverts `INVALID_CALLER` for the same attacker.

## Diagrams

```mermaid
flowchart TD
    A["Refund walletAddress length != 20"] --> B["receiver = msg.sender"]
    B --> C{"bots or msg.sender == receiver?"}
    C -->|"always true"| D["Transfer refund to attacker"]
    E["EVM length == 20"] --> F["receiver = decoded address"]
    F --> G["Unauthorized caller reverts"]
```

## Impact

Complete theft of all non-EVM-bound refund inventory at gas cost only. Legitimate users on Bitcoin and similar chains permanently lose those funds.

## Fix

**Stop defaulting the refund receiver to the caller.** `claimRefund()` declares `receiver`
with no default, so it is set only when the stored wallet is a 20-byte EVM address, and the
tokens go to the authorized `msg.sender` (the receiver itself or a refund bot). The
authorization check, the storage layout and the external interface are unchanged. This is the
fix DODO shipped for this finding
([omni-chain-contracts PR 24, commit 928d1e4](https://github.com/Skyewwww/omni-chain-contracts/pull/24/commits/928d1e4f0b28429db9f0d5a2ab162fa1376dc328)).

```diff
         RefundInfo storage refundInfo = refundInfos[externalId];
         require(refundInfo.amount > 0, "no refund");
 
-        address receiver = msg.sender; // Default to caller
+        address receiver; // FIX: no default to the caller; a non-EVM wallet leaves it address(0)
         if (refundInfo.walletAddress.length == 20) {
             receiver = address(uint160(bytes20(refundInfo.walletAddress)));
         }
         // FIX: for non-EVM wallets require bots[msg.sender] only; never set receiver = msg.sender
-        require(bots[msg.sender] || msg.sender == receiver, "INVALID_CALLER"); // @> VULN: when walletAddress.length != 20, receiver stays msg.sender so the check is always true — any caller steals non-EVM refunds
+        require(bots[msg.sender] || msg.sender == receiver, "INVALID_CALLER"); // non-EVM wallet: only a bot passes
 
         address token = refundInfo.token;
         uint256 amount = refundInfo.amount;
         delete refundInfos[externalId];
-        require(MockERC20(token).transfer(receiver, amount), "xfer");
+        require(MockERC20(token).transfer(msg.sender, amount), "xfer"); // FIX: pay the authorized caller (the receiver or a bot)
     }
```

**Why it stops the exploit.** The attack relies on `msg.sender == receiver` being trivially
true when the wallet is not 20 bytes. With no default, the 42-byte Bitcoin wallet leaves
`receiver` at `address(0)`; the Exploit is neither a bot nor `address(0)`, so `claimRefund`
reverts with `INVALID_CALLER` before the record is deleted. The gateway keeps all 10,000
TOKEN.Z and the refund record stays for the bots to deliver. Paying `msg.sender` instead of
`receiver` keeps the bot path working: without it a bot's claim of a non-EVM refund would send
the tokens to `address(0)`.

**Provenance.** Sherlock's judging thread for this issue states the team fixed it in
omni-chain-contracts PR 24. That PR was closed rather than merged through GitHub, but its single
commit 928d1e4 is in the repository's `master` history. The patch takes the commit's
`claimRefund` change; its other edits (checking that the refund exists first, caching token and
amount before the `delete`, the event arguments) already match this reduction or have no
counterpart in it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.sol](patch/src/test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.sol);
[test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu_patch.sol](test/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_nonEvmRefundStolen` (control, original code) | PASS: the Exploit takes the 10,000 TOKEN.Z Bitcoin refund, gateway balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_CALLER`; gateway keeps 10,000 TOKEN.Z, refund record kept, another stranger is rejected too |
| `test_patched_botClaimsNonEvmRefund` (bot path) | PASS: a refund bot claims a Bitcoin-bound refund and receives the 100 tokens; record deleted |
| `test_patched_evmUserClaimsOwnRefund` (EVM path) | PASS: a stranger is rejected, the owner of the 20-byte wallet claims and receives 100 tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the authorization check that
now reverts.

## Sources

- [AuditVault finding #58582](https://github.com/Auditware/AuditVault/blob/main/findings/58582-h-5-unauthorized-claim-of-non-evm-chain-refunds-in-claimrefu.md)
- [Sherlock judging issue #873](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging/issues/873)
- Reduced source: [sherlock-audit/2025-05-dodo-cross-chain-dex](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex/blob/main/omni-chain-contracts/contracts/GatewayCrossChain.sol) — `claimRefund`
