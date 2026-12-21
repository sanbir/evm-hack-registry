# Etherspot — wallet B spends 1000 GLUE from wallet A

> **Vulnerability classes:** vuln/access-control/fake-account-substitution · vuln/access-control/missing-check · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete_exp.sol](test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.md -->
<!-- date: 2025-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — wallet B calls `preCheck` with wallet A's address and takes **1000 GLUE** from A |
| **Protocol** | Etherspot `CredibleAccountModule` |
| **Vulnerable code** | `preCheck` |
| **Bug class** | The hook wallet is not `msg.sender` |
| **Finding** | Shieldify — Credible Account Module, July 2025 · id 61413 / H-03 |
| **Report** | [Etherspot-CredibleAccountModule-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.md) |
| **Status** | Fixed by Etherspot. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

When the module is installed as a hook, the wallet calls `preCheck` before execution. The function decodes the wallet from `msgData` and uses that address as the session owner. It never checks that the decoded wallet is `msg.sender`. Wallet B encodes wallet A and **1000 GLUE**. `preCheck` pulls 1000 GLUE from A to B and adds 1000 to A's locked total. A did not call. B is not A.

The fixed `preCheck` reverts `WalletMismatch` unless `msg.sender == sender`. The same payload from B moves 0, and A still holds 1000 GLUE.

## Vulnerable code

The report's body is the decode. This reduction keeps that decode and shows the transfer it authorizes:

```solidity
function preCheck(address, uint256, bytes calldata msgData) external returns (bytes memory hookData) {
    (address sender, uint256 amount) = abi.decode(msgData, (address, uint256));
    // @> VULN: sender is taken from the payload and is not checked against msg.sender
    token.transferFrom(sender, msg.sender, amount);
    locked[sender] += amount;
    hookData = abi.encode(sender, locked[sender]);
}
```

```diff
 (address sender, uint256 amount) = abi.decode(msgData, (address, uint256));
+if (msg.sender != sender) revert WalletMismatch(msg.sender, sender);
 token.transferFrom(sender, msg.sender, amount);
```

## Attack walkthrough

1. Wallet A is minted **1000 GLUE** and approves the module.
2. Wallet B builds `abi.encode(wallet A, 1000 ether)`.
3. B calls `preCheck(B, 0, payload)`. `msg.sender` is B. The decoded sender is A.
4. `transferFrom` moves **1000 GLUE** from A to B. `locked[A]` becomes 1000.
5. The hook return value names A. B's address is not A's. B's balance is 1000 GLUE and A's is 0.

Control: B sends the same payload to the fixed module. The call reverts `WalletMismatch`. A still holds 1000 GLUE. B holds 0.

## Diagrams

```mermaid
flowchart TD
  A["Wallet A holds 1000 GLUE and approves the module"] --> B["Wallet B encodes A and 1000 in msgData"]
  B --> C["B calls preCheck"]
  C --> D["sender is decoded as A and is not compared to B"]
  D --> E["transferFrom moves 1000 GLUE from A to B"]
  E --> F["B holds 1000 and A holds 0"]
```

## Impact

Any wallet that installed the hook can name another wallet in `preCheck` and move that wallet's approved balance. Here B takes **1000 GLUE** from A and the module records the charge against A.

## Remediation

Require `msg.sender == sender` at the start of `preCheck` and `postCheck` before any balance or session write. A hook call may only account the wallet that actually called.

## Sources

- [AuditVault finding 61413](https://github.com/Auditware/AuditVault/blob/main/findings/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.md)
- [Shieldify Etherspot Credible Account Module review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md)
- Reviewed module: [etherspot-modular-accounts@d4774db `src/modules/validators/CredibleAccountModule.sol`](https://github.com/etherspot/etherspot-modular-accounts/blob/d4774db9f544cc6f69000c55e97627f93fe7242b/src/modules/validators/CredibleAccountModule.sol)

### Taxonomy

- `severity/high`
- `vuln/access-control/fake-account-substitution` · `vuln/access-control/missing-check` · `vuln/logic/missing-check`

## Fix

**Require preCheck's decoded wallet to be the caller.** `preCheck` now reverts with
`WalletMismatch` unless the `sender` decoded from `msgData` is `msg.sender`. The
`transferFrom`, the `locked` write, the return encoding, the storage layout and the
external interface are unchanged.

```diff
     mapping(address => uint256) public locked;
 
+    error WalletMismatch(address caller, address sender);
+
     constructor(Token token_) {
         token = token_;
     }

     function preCheck(address, uint256, bytes calldata msgData) external returns (bytes memory hookData) {
         (address sender, uint256 amount) = abi.decode(msgData, (address, uint256));
-        // @> VULN: sender is taken from the payload and is not checked against msg.sender
+        // FIX: the payload wallet must be the caller
+        if (msg.sender != sender) revert WalletMismatch(msg.sender, sender);
         token.transferFrom(sender, msg.sender, amount);
```

**Why it stops the exploit.** Wallet B calls `preCheck` with `abi.encode(wallet A, 1000 ether)`.
The decoded `sender` is A and `msg.sender` is B, so the new check reverts with `WalletMismatch`
before `transferFrom`. `run()` rolls back: A is never charged, `locked[A]` stays 0, and B
receives 0 GLUE. The patched Playground run records profit 0.

**Provenance.** Shieldify recommended checking that `sender` in `preCheck` and `postCheck` is
`msg.sender` ([H-03](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-CredibleAccountModule-Security-Review.md)).
Etherspot marked the finding Fixed. In [commit bbbbf94](https://github.com/etherspot/etherspot-modular-accounts/commit/bbbbf94613b481f829e7e50904b676ee12bedc62)
they instead restricted `preCheck` to the `HookMultiPlexer` and required the named sender to
have the hook initialized. That multiplexer gate does not fit this reduction: the wallet calls
`preCheck` directly, and the synthetic transfer pays `msg.sender`. The patch applies the audit
recommendation, which is also the check already used by this PoC's `CredibleAccountModuleFixed`
control. `postCheck` is not in this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.sol](patch/src/test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete.sol);
[test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete_patch.sol](test/61413-h-03-the-prepostcheck-is-not-authorizing-the-wallet-paramete_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wallet_b_spends_wallet_a` (control, original code) | PASS: B takes 1000 GLUE from A; `locked[A]` is 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `WalletMismatch`; B holds 0; mint and approve roll back |
| `test_patched_walletCanChargeOwnBalance` (honest path) | PASS: A charges its own 1000 GLUE through `preCheck`; B's later call naming A reverts and A still holds 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the `msg.sender`/`sender` check
that now reverts.
