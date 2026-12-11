# Redacted Cartel (wxBTRFLY) Exploit — Faulty `transferFrom` Allowance Logic

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [wxBTRFLY](sources/wxBTRFLY_186E55).

---

## Key info

| | |
|---|---|
| **Loss** | Allowance hijack — an attacker can assign a victim's allowance to themselves and steal their wxBTRFLY (the PoC transfers Alice's full 89.011 balance to Bob) |
| **Vulnerable contract** | `wxBTRFLY` — [`0x186E55C0BebD2f69348d94C4A27556d93C5Bd36C`](https://etherscan.io/address/0x186E55C0BebD2f69348d94C4A27556d93C5Bd36C#code) |
| **Chain / block / date** | Ethereum mainnet / 13,908,185 / Mar 2022 |
| **Bug class** | Faulty custom `transferFrom` — the non-standard ERC20 approval/transfer logic mangles the allowance/owner/spender relationship so that an operator can redirect an *existing* allowance to a third party. |

---

## TL;DR

wxBTRFLY implemented a custom `transferFrom`/approval path with "operator" semantics that did not match
standard ERC20. As the PoC header states:

> A faulty implementation of standard `transferFrom()` ERC-20 function in wxBTRFLY token. The
> vulnerability would have allowed a malicious attacker to assign a user's allowance to themselves,
> enabling the attacker to steal that user's funds.

The PoC demonstrates the value transfer:
- Alice approves `AliceContract` for her full balance (89,011,248,549,237,373,700).
- Via the faulty allowance/operator logic, the attacker causes Bob's balance to become Alice's full
  balance: `Bob wxBTRFLY Token Balance: 89011248549237373700` — i.e. Alice's entire holding moved to
  Bob without Alice authorising Bob.

Because the approval accounting tied the *spender* relationship to the wrong party, an address that
obtained (or was granted) operator status could invoke a `transferFrom`-style path that debited a user
and credited an arbitrary recipient, effectively forging the user's consent.

---

## Root cause

A **non-standard, buggy ERC20 `transferFrom`/allowance implementation.** Canonical ERC20 semantics are
strict: `transferFrom(from, to, amount)` requires `allowance[from][msg.sender] >= amount` and decrements
`allowance[from][msg.sender]`. The wxBTRFLY implementation diverged (operator registry + custom
allowance bookkeeping), and the divergence let an operator/spender perform a transfer whose debit and
credit were not bound to a real owner→spender approval — assigning the victim's spending power to the
attacker.

This is the canonical risk of hand-rolling ERC20 logic instead of inheriting OZ's audited ERC20.

---

## Preconditions

- A victim (Alice) has approved some contract/operator.
- The attacker is able to invoke the faulty `transferFrom` path (operator status, or the logic flaw
  grants it).

---

## Diagrams

```mermaid
flowchart TD
    AL["Alice approves AliceContract (full balance)"] --> F["faulty transferFrom/operator logic"]
    BOB["attacker invokes transferFrom crediting Bob"] --> F
    F --> MV["Alice's balance → Bob, without Alice↔Bob approval"]
    MV --> OUT(["Bob balance = 89011248549237373700 (Alice's full holding)"])

    style F fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Use the standard OZ ERC20** `transferFrom`/`_spendAllowance`; do not roll custom operator/allowance
   bookkeeping.
2. **If operators are required**, model them as an *additional* layer (`_approve` + `operators` mapping)
   that never weakens the standard `allowance[from][spender]` check.
3. **Property tests**: `transferFrom(from, to, x)` must revert unless `allowance[from][msg.sender] >= x`
   (or msg.sender==from), and must decrement exactly that allowance.
4. **Audit all deviations** from ERC20 (rebasing, operator, blocklist) — each is a recurring bug source.

---

## Fix

**Spend the caller's own allowance in transferFrom.** `FrozenToken.transferFrom()` now reads
`allowance(sender, msg.sender)` instead of `allowance(sender, recipient)` before it writes the
caller's new allowance, which is what OpenZeppelin's `ERC20.transferFrom()` does. One argument
changes; the `onlyAuthorisedOperators` gate, the storage layout and the interface stay the same.

```diff
   function transferFrom(address sender, address recipient, uint256 amount) public virtual override onlyAuthorisedOperators returns (bool) {
     _transfer(sender, recipient, amount);
-    _approve(sender, msg.sender, allowance(sender, recipient ).sub(amount, "ERC20: transfer amount exceeds allowance"));
+    _approve(sender, msg.sender, allowance(sender, msg.sender).sub(amount, "ERC20: transfer amount exceeds allowance"));
     return true;
   }
```

**Why it stops the exploit.** The attack relies on the zero-amount call
`transferFrom(Alice, AliceContract, 0)` writing `allowance(Alice, AliceContract)` into
`allowance(Alice, Bob)`. With the fix that call reads `allowance(Alice, Bob)`, which is 0, and
writes 0 back, so Bob gets no allowance and Alice's approval to `AliceContract` is untouched. Bob's
follow-up `transferFrom(Alice, Bob, 89011248549237373700)` then reverts with
`ERC20: transfer amount exceeds allowance`: Alice keeps all 89.0112 wxBTRFLY and Bob gains nothing.

**Provenance.** The bug was reported through Immunefi, and Immunefi's
[bugfix review](https://immunefi.com/blog/bug-fix-reviews/redacted-cartel-custom-approval-logic-bugfix-review/)
describes the shipped fix: a new wxBTRFLY version without the `FrozenToken` contract, relying on
OpenZeppelin's ERC-20 `transferFrom()`. That redeploy drops the freeze state and changes the storage
layout, so it cannot replace the code at the old address. The patch here is our in-place version of
the same fix: the override's allowance read becomes the OpenZeppelin one, and the freeze gate stays.

**Verified with Foundry.** The patched source ([patch/src/wxBTRFLY.sol](patch/src/wxBTRFLY.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the live wxBTRFLY at the fork block
([patch/runtime/](patch/runtime/0x186e55c0bebd2f69348d94c4a27556d93c5bd36c.hex)).
[test/RedactedCartel_patch.sol](test/RedactedCartel_patch.sol) runs the same calls against both
versions:

```bash
_shared/run_poc.sh 2022-03-RedactedCartel_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_allowanceHijackDrainsAlice` (control, original code) | PASS: `allowance(Alice, Bob)` becomes 89.0112 wxBTRFLY after the 0-amount call; Bob takes Alice's full 89.0112 wxBTRFLY |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `allowance(Alice, Bob)` stays 0; the drain reverts with `ERC20: transfer amount exceeds allowance`; Alice keeps 89.0112 wxBTRFLY, Bob 0 |
| `test_patched_approvedSpenderTransferFrom` (functionality) | PASS: an approved spender moves tokens and its own allowance is decremented; going over it, or calling with no allowance, reverts |
| `test_patched_freezeGateUnchanged` (functionality) | PASS: while the token is frozen an unauthorised `transferFrom` still reverts with the `Frozen:` message |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the corrected allowance read in
Bob's zero-amount `transferFrom`.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-RedactedCartel_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 13,908,185). Infura mainnet in `foundry.toml`.
- Result: `[PASS]` — `Bob wxBTRFLY Token Balance: 89011248549237373700` (Alice's full balance stolen).

---

*Reference: Redacted Cartel wxBTRFLY faulty `transferFrom` allowance logic, Mar 2022.*
