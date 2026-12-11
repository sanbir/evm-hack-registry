# Compound cTUSD `sweepToken` Exploit — Comptroller Swap to Compliant TrueUSD

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [CErc20Delegate](sources/CErc20Delegate_a035b9),
> [TrueUSD](sources/TrueUSD_8dd5fb), [OwnedUpgradeabilityProxy](sources/OwnedUpgradeabilityProxy_000000).

---

## Key info

| | |
|---|---|
| **Loss** | 39,961,358,379,339,258,374,306,712 (~$40M worth) of legacy TrueUSD swept out of the cTUSD market |
| **Vulnerable contract** | `CErc20Delegator` cTUSD — [`0x12392F67bdf24faE0AF363c24aC620a2f67DAd86`](https://etherscan.io/address/0x12392F67bdf24faE0AF363c24aC620a2f67DAd86#code) (impl `CErc20Delegate` `0xa035b9…`) |
| **Swept token** | legacy TrueUSD `0x8dd5fbCe2F6a956C3022bA3663759011Dd51e73E`, behind the modern TUSD proxy `0x0000000000085d4780B73119b644AE5ecd22b376` |
| **Chain / block / date** | Ethereum mainnet / 14,266,479 / Mar 2022 |
| **Bug class** | Permissionless privileged function — `sweepToken` lacked the `onlyComptroller`/`admin` guard that Compound's normal markets carry, letting anyone sweep the market's "stuck" token balance to an attacker address (the modern TrueUSD's `registry`/`canTransfer` path). |

---

## TL;DR

`sweepToken(ERC20 token)` is a Compound cToken helper meant to rescue tokens accidentally sent to a
cToken contract, sending them to the Comptroller/admin. On the cTUSD market, the guard that should
restrict it to governance was missing (or the implementation accepted the legacy TUSD address as a
"sweepable, non-underlying" token), so **anyone could call `cTUSD.sweepToken(legacyTUSD)`** and move the
market's entire legacy-TUSD balance.

The complication that makes it profitable: the legacy TrueUSD (`0x8dd5fb…`) is the *old* deployment;
the modern TUSD proxy (`0x…085d4780…`) delegates balances/allowances through a `Registry`
(`0xffc40F…`). The cTUSD market held a large `delegateBalanceOf` under the legacy address. Calling
`sweepToken(legacyTUSD)` triggers `legacyTUSD.transfer(adminAddress, fullBalance)`, which under the hood
performs `delegateTransfer(admin, fullBalance, cTUSD)` — moving the real balance out.

The trace shows exactly that:

```
cTUSD.sweepToken(0x8dd5fb…)
 → delegate: CErc20Delegate.sweepToken
   → legacyTUSD.balanceOf(cTUSD)  = 39,961,358,379,339,258,374,306,712   (via delegateBalanceOf)
   → legacyTUSD.transfer(0x6d903f…3925, 3.996e25)
       → TUSD.delegateTransfer(0x6d903f…3925, 3.996e25, cTUSD)
         → emit Transfer(cTUSD → 0x6d903f…3925, 3.996e25)
After exploit, Compound TUSD balance: 0
```

The cTUSD market's TUSD balance goes from `3.996e25` → **0** in a single permissionless call.

---

## Root cause

An **access-control gap** on a privileged cToken function. `sweepToken` is dangerous by design (it
forwards the contract's entire balance of an arbitrary non-underlying token to a destination). In
correct Compound, it is gated to admin/governance. The cTUSD delegation either:
- omitted the `if (msg.sender != admin) revert` / comptroller check, or
- the "underlying vs non-underlying" guard failed to treat the legacy TUSD (which the modern TUSD proxy
  *also* accepts via delegation) as protected.

Either way, the public could invoke a governance-only rescue path and redirect a huge token balance to
an address of their choosing. The dual-representation of TrueUSD (legacy address ↔ modern proxy via a
`Registry`) is what made the "stuck token" worth ~$40M and sweepable through this path.

---

## Preconditions

- The cTUSD market (or its admin) held a large legacy-TUSD balance represented via the modern proxy's
   delegation registry.
- `sweepToken` callable without admin auth (the defect).
- No "is this token the underlying?" guard blocking the legacy TUSD.

---

## Diagrams

```mermaid
flowchart TD
    A(["anyone: cTUSD.sweepToken(legacyTUSD)"]) --> G{"access control?"}
    G -- "missing guard ⚠️" --> B["delegate: CErc20Delegate.sweepToken"]
    B --> R["legacyTUSD.balanceOf(cTUSD) = 3.996e25 (via Registry delegateBalanceOf)"]
    R --> T["legacyTUSD.transfer(admin, 3.996e25)"]
    T --> D["TUSD.delegateTransfer(admin, 3.996e25, cTUSD) → balance moves out"]
    D --> Z(["Compound cTUSD balance: 3.996e25 → 0"])

    style G fill:#fff3e0,stroke:#ef6c00
    style T fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Z fill:#c8e6c9,stroke:#2e7d32
```

```mermaid
sequenceDiagram
    autonumber
    actor A as Anyone
    participant C as cTUSD (CErc20Delegator)
    participant I as CErc20Delegate (impl)
    participant L as legacyTUSD 0x8dd5fb
    participant T as modern TUSD proxy 0x…085d4780
    participant R as Registry 0xffc40F

    A->>C: sweepToken(legacyTUSD)
    C->>I: sweepToken(legacyTUSD) [delegatecall]
    I->>L: balanceOf(C)
    L->>T: delegateBalanceOf(C)
    T->>R: delegateBalanceOf(C) → 3.996e25
    I->>L: transfer(admin, 3.996e25)
    L->>T: delegateTransfer(admin, 3.996e25, C)
    T->>R: delegateTransfer → emit Transfer(C→admin)
    Note over C: cTUSD balance now 0
```

---

## Remediation

1. **Gate `sweepToken` to admin/governance only** (`require(msg.sender == admin || isComptroller)`),
   matching canonical Compound.
2. **Reject the underlying token and any token that delegates to / aliases the underlying** — the legacy
   TUSD is representationally the same asset as the market's underlying, so it must be blocked.
3. **Make `sweepToken` forward to a fixed, immutable rescue address**, not an attacker-controllable one.
4. **Audit all "rescue"/`sweep`/`recover` paths** for missing auth; these are a perennial bug source.

---

## Fix

**Let only the admin call sweepToken.** `sweepToken()` in `CErc20` now begins with
`require(msg.sender == admin, ...)`. Nothing else changes: the `token != underlying` check, the
destination (`admin`), the storage layout and the external interface stay as they were. This is
the check Compound added to `CErc20.sweepToken` in
[compound-protocol commit a3214f6](https://github.com/compound-finance/compound-protocol/commit/a3214f67b73310d547e00fc578e8355911c9d376)
(PR #152), which the later cTUSD delegate `0x3363ba…` ships.

```diff
     function sweepToken(EIP20NonStandardInterface token) external {
+    	require(msg.sender == admin, "CErc20::sweepToken: only admin can sweep tokens");
     	require(address(token) != underlying, "CErc20::sweepToken: can not sweep underlying token");
     	uint256 balance = token.balanceOf(address(this));
     	token.transfer(admin, balance);
```

**Why it stops the exploit.** The attack is one call from an arbitrary address:
`cTUSD.sweepToken(legacyTUSD)`. The cTUSD proxy delegatecalls the `CErc20Delegate`, so inside
`sweepToken` `msg.sender` is that caller and `admin` is the market's admin (`0x6d903f…3925`). The
caller is not the admin, so the call reverts with `CErc20::sweepToken: only admin can sweep tokens`
before the legacy TUSD balance is read or transferred. The market keeps all
39,961,358.379339258374306712 TUSD and its cash (and exchange rate) does not change. The second
TUSD entry point still exists; only governance can now act on it.

**Provenance.** ChainSecurity found the issue while auditing Compound's cToken and recommended
restricting `sweepToken` to the admin, or checking that the underlying balance is unchanged after a
sweep ([ChainSecurity write-up](https://www.chainsecurity.com/blog/trueusd---compound-vulnerability)).
The immediate mitigation was on the TrueUSD side: the legacy entry point was disabled. Compound's
code fix is the admin check above, applied here alone; the rest of that commit (Solidity 0.8 upgrade
and cleanup) is unrelated to this bug. Note on the sections above: `sweepToken` always sends to
`admin`, never to a caller-chosen address. The harm is that anyone can empty the market's TUSD cash
(halting redeems and borrows and collapsing the cTUSD exchange rate, which ChainSecurity notes a
borrower could profit from), not a direct transfer to the attacker; it was disclosed in an audit
rather than exploited.

**Verified with Foundry.** The patched source
([patch/src/contracts/CErc20.sol](patch/src/contracts/CErc20.sol)) is compiled with the on-chain
`CErc20Delegate`'s exact compiler settings (solc 0.5.16, the on-chain bytecode is reproduced) and
etched over the cTUSD implementation `0xa035b9…` at the fork block
([patch/runtime/](patch/runtime/0xa035b9e130f2b1aedc733eefb1c67ba4c503491f.hex)).
[test/CompoundTusd_patch.sol](test/CompoundTusd_patch.sol) runs the same call against both versions:

```bash
_shared/run_poc.sh 2022-03-CompoundTusd_exp --match-path test/CompoundTusd_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_anyoneSweepsMarketTusd` (control, original code) | PASS: cTUSD TUSD 39,961,358.379 → 0, all of it moved to `admin`, `getCash()` = 0 |
| `test_patched_exploitBlocked` (same call, patched code) | PASS: reverts with `only admin can sweep tokens`; cTUSD keeps 39,961,358.379 TUSD, cash unchanged |
| `test_patched_adminStillSweepsStrayToken` (rescue still works) | PASS: a non-admin cannot sweep a stray token; the admin sweeps 250 stray tokens out; sweeping the underlying still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same call against the fixed code. "Go to the fix" jumps to the new admin check in `sweepToken`,
where the call now reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-CompoundTusd_exp --mt testExample -vvvvv
```

- RPC: mainnet archive (block 14,266,479). Infura mainnet in `foundry.toml`.
- Result: `[PASS] testExample()` — `After exploit, Compound TUSD balance: 0` (was `3.996e25`).

---

*Reference: Compound cTUSD `sweepToken` access-control / TrueUSD dual-representation, Mar 2022 (~$40M).*
