# CEXISWAP Exploit — Unprotected `initialize()` + UUPS Arbitrary Upgrade Drain

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dependency/upgradeable-contract

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not compile under a whole-project build, so this one was extracted).
> Full verbose trace: [output.txt](output.txt). PoC: [test/CEXISWAP_exp.sol](test/CEXISWAP_exp.sol).
>
> **Verified source:** the CEXISWAP contract is **NOT verified on Etherscan**, so no
> Solidity source could be downloaded into [`sources/`](sources/). The analysis below is reconstructed
> from the deployed bytecode, the execution trace, the ERC-1967/AccessControl storage layout, and the known role keccak hashes.
> Every storage slot and role hash cited has been verified against the trace and against OpenZeppelin's
> standard constants (see [Root cause](#root-cause--why-it-was-possible)).

---

## Key info

| | |
|---|---|
| **Loss** | **30,000 USDT** (~$29,966) drained from the CEXISWAP contract |
| **Vulnerable contract** | `CEXISWAP` (upgradeable UUPS contract, used directly and not through a proxy) — [`0xB8a5890D53dF78dEE6182A6C0968696e827E3305`](https://etherscan.io/address/0xb8a5890d53df78dee6182a6c0968696e827e3305) |
| **Victim** | The CEXISWAP contract itself — it held 30,000 USDT |
| **Attacker EOA** | [`0x060C169C4517D52c4BE9a1Dd53e41a3328d16F04`](https://etherscan.io/address/0x060c169c4517d52c4be9a1dd53e41a3328d16f04) |
| **Attacker contract** | [`0x8C425Ee62D18b65Cc975767C27c42dE548D133A1`](https://etherscan.io/address/0x8c425ee62d18b65cc975767c27c42de548d133a1) (also the malicious implementation) |
| **Attack tx** | [`0xede72a74d8398875b42d92c550539d72c830d3c3271a7641ee1843dc105de59e`](https://etherscan.io/tx/0xede72a74d8398875b42d92c550539d72c830d3c3271a7641ee1843dc105de59e) |
| **Chain / block / date** | Ethereum mainnet / 18,182,606 / Sep 21, 2023 06:56 UTC (PoC forks at 18,182,605) |
| **Compiler** | Solidity `^0.8.9` (per on-chain bytecode metadata; PoC test uses `^0.8.10`) |
| **Bug class** | Unprotected `initialize()` that can be called again → privilege takeover → UUPS arbitrary upgrade & arbitrary-code `delegatecall` |
| **Analysis ref** | Decurity — https://twitter.com/DecurityHQ/status/1704759560614126030 |

---

## TL;DR

CEXISWAP is a contract with **UUPS upgrade functions and AccessControl roles** whose `initialize()`
function is **callable by anyone, any number of times**: the bytecode has no "already initialized" check.
It had been set up before and held 30,000 USDT, so an attacker simply:

1. **Called `initialize(...)`** passing *its own* address as treasury, community, admin and strategy.
   This granted the attacker `ADMIN_ROLE` (and two custom roles) — full control of the contract.
2. **Called `upgradeToAndCall(maliciousImpl, exploit2())`** — because the attacker now held the
   upgrade-authorized role, UUPS let it point the implementation at its own contract **and immediately
   `delegatecall` into it** in the same transaction.
3. Inside the `delegatecall`, `exploit2()` ran *as the CEXISWAP contract* and executed
   `USDT.transfer(owner, USDT.balanceOf(address(this)))` — sending the contract's entire **30,000 USDT**
   balance to the attacker.

No flash loan, no price manipulation, no economic setup. It is a pure **access-control
failure**: an unguarded initializer hands over the keys, and UUPS turns "I am admin" into "I can run
arbitrary code as the contract."

---

## Background — what CEXISWAP is

CEXISWAP (`0xB8a5890D…E3305`) is an **OpenZeppelin-style upgradeable contract** using the **UUPS**
upgrade pattern. It was used **directly, without a proxy in front of it**: the address itself holds the
full 16.5 KB of code, the USDT and the settings, and its ERC-1967 implementation slot was empty (`0`)
before the attack. The bytecode and trace show its design even without verified source:

- **It is `AccessControlUpgradeable`-based.** During the attacker's `initialize()` call the trace emits
  three `RoleAdminChanged` and three `RoleGranted` events for these roles, and writes role membership
  to the standard `_roles` mapping (the `@ 0x…: 0 → 1` storage writes):

  | Role hash (from trace) | Decoded |
  |---|---|
  | `0xa49807205ce4d355092ef5a8a18f56e8913cf4a201fbe287825b095693c21775` | `keccak256("ADMIN_ROLE")` ✓ |
  | `0x5d8e12c39142ff96d79d04d15d1ba1269e4fe57bb9d26f43523628b34ba108ec` | custom role (e.g. treasury/community) |
  | `0x88aa719609f728b0c5e7fb8dd3608d5c25d497efbb3b9dd64e9251ebba101508` | custom role (e.g. strategy/community) |

  All three were **granted to the attacker**, and each role's *admin* role was set to `ADMIN_ROLE`.

- **It is `UUPSUpgradeable`.** The implementation pointer lives in the canonical ERC-1967 slot
  `0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc`
  (`= keccak256("eip1967.proxy.implementation") - 1`, verified to match the PoC's
  `IMPLEMENTATION_SLOT` at [test/CEXISWAP_exp.sol:50](test/CEXISWAP_exp.sol#L50)). Upgrades go through
  `upgradeToAndCall(newImpl, data)`, which writes that slot then `delegatecall`s `data` into `newImpl`.

- **It held real funds.** At the fork block the contract held **30,000 USDT** (trace:
  `USDT::balanceOf(CEXISWAP) → 30000000000`, i.e. `3e10 / 1e6`). USDT (`0xdAC17…831ec7`) is the prize.

Config-style state the `initialize()` overwrote (from the `storage changes` block of the
`initialize` call):

| Slot | Before (decoded) | After |
|---|---|---|
| `254` | `0x2260fac5e5542a773aa44fbcfedf7c193bc2c599` (WBTC addr) | attacker |
| `255` | `0xdAC17F958D2ee523a2206206994597C13D831ec7` (USDT addr) | attacker |
| `256` | `0x19d6d5aebeae778586f73786108b04e9910b1ccd` | attacker |
| `251`, `252` | packed name/ticker strings (`"CEXISWAP"`, `"v1"`) | `"HAX"` |

The "before" column also shows that the contract **had already been initialized** by its owner: the name,
the ticker and the addresses were set. The attacker's call simply replaced them.

The point is not what these slots mean precisely — it is that **`initialize()` rewrote privileged
configuration and role membership with attacker-supplied addresses, with no guard preventing a second
(hostile) caller from doing so.**

---

## The vulnerable code

> The contract is unverified, so the snippets below are the **canonical OpenZeppelin patterns**
> that the trace proves CEXISWAP used. The bug is in how these standard pieces were wired, not in
> OpenZeppelin itself.

### 1. An unprotected initializer

A correctly written upgradeable contract guards `initialize()` with OpenZeppelin's `initializer`
modifier, so it can run **exactly once**:

```solidity
// CORRECT pattern — what CEXISWAP should have had
function initialize(
    string memory name_, string memory ticker_,
    address treasury, address community, address admin, address strategy
) public initializer {                         // ← runs once, ever
    __AccessControl_init();
    __UUPSUpgradeable_init();
    _grantRole(ADMIN_ROLE, admin);
    ...
}
```

The trace shows CEXISWAP's `initialize()` **executing successfully for the attacker** — granting roles,
rewriting config, emitting `RoleGranted` — at a block where the contract was already set up and funded.
The bytecode explains why: there is **no initializer guard at all**. The call neither reads nor writes an
`_initialized` flag, and OpenZeppelin's message `Initializable: contract is already initialized` does not
appear in the code. The function was left callable by an arbitrary address, again and again, which is the
root vulnerability:

```solidity
// EFFECTIVE behavior on-chain (no one-shot guard enforced against the attacker)
function initialize(..., address admin, ...) public {   // ← anyone can call
    _grantRole(ADMIN_ROLE, admin);                       // admin = attacker
    ...
}
```

### 2. UUPS upgrade authorized by the now-attacker-held role

UUPS gates upgrades behind `_authorizeUpgrade`, which CEXISWAP tied to its admin role:

```solidity
// CEXISWAP's effective upgrade authorization
function _authorizeUpgrade(address newImpl)
    internal override onlyRole(ADMIN_ROLE) {}            // attacker now holds ADMIN_ROLE

function upgradeToAndCall(address newImpl, bytes memory data) external payable {
    _authorizeUpgrade(newImpl);                          // passes — attacker is admin
    _upgradeToAndCallUUPS(newImpl, data);                // set ERC-1967 slot, then delegatecall(data)
}
```

Once step 1 made the attacker an `ADMIN_ROLE` holder, `_authorizeUpgrade` no longer protects anything.
`upgradeToAndCall` becomes a **general-purpose "run arbitrary code in my storage context"** primitive.

### 3. The attacker's malicious implementation (the actual fund transfer)

From the PoC, the malicious implementation's payload is trivially a token sweep — executed via
`delegatecall`, so `address(this)` is CEXISWAP, and its USDT is sent away:

```solidity
// test/CEXISWAP_exp.sol — runs as a delegatecall inside CEXISWAP
function exploit2() external {
    USDT.transfer(owner, USDT.balanceOf(address(this))); // address(this) == CEXISWAP
}
```

([test/CEXISWAP_exp.sol:63-66](test/CEXISWAP_exp.sol#L63-L66))

---

## Root cause — why it was possible

The attack composes **two independent failures**, in a contract that holds funds:

1. **Unprotected initializer (the entry).**
   `initialize()` hands out `ADMIN_ROLE`, so it must run only once and only for the deployer. CEXISWAP's
   version checks neither. Any caller can run it at any time, even after the owner has already done so,
   and name themselves as admin (verified by the `RoleGranted(ADMIN_ROLE, attacker)` event and the
   `_roles` storage write `@ 0x37cf59f2…1400: 0 → 1`).

   This is the classic "unprotected initializer" bug (same family as the Parity wallet freeze and
   numerous `*-Upgradeable` takeovers).

2. **UUPS upgrade authority = arbitrary code execution (the weaponization).**
   With `_authorizeUpgrade` gated only on `ADMIN_ROLE`, holding that role is equivalent to **total
   control**: the attacker pointed the implementation at its own contract and used the
   `upgradeToAndCall` data argument to `delegatecall` `exploit2()` **atomically in the same
   transaction**. Running as CEXISWAP, that code moved its USDT to the attacker.

The deeper lesson: **for an upgradeable contract, "who can become admin" and "who can upgrade" are the
*entire* security model.** A single unguarded `initialize()` collapses both. There was no need to
attack any token logic, AMM, or oracle — the upgrade machinery itself handed over the funds.

---

## Preconditions

- CEXISWAP's `initialize()` is callable by an arbitrary address at the target block (it has no
  one-shot guard). ✓ — shown by the bytecode and the trace.
- The contract is **UUPS** with `_authorizeUpgrade` gated on a role that `initialize()` grants to the
  caller's chosen `admin`. ✓ — `upgradeToAndCall` succeeds for the attacker.
- The contract **holds value** (30,000 USDT). ✓.
- **No capital required.** The exploit transfers value *out of the victim*; the attacker spends only
  gas. It is not flash-loan-dependent (nothing to borrow), it is simply free.

---

## Step-by-step attack walkthrough (with ground-truth from the trace)

The whole exploit is one transaction calling `Exploiter::exploit()`
([test/CEXISWAP_exp.sol:57-60](test/CEXISWAP_exp.sol#L57-L60)), which internally does two calls into
CEXISWAP. All values below are read directly from [output.txt](output.txt).

| # | Step | Call | On-chain effect (from trace) |
|---|------|------|------------------------------|
| 0 | **Initial** | — | CEXISWAP holds **30,000 USDT** (`balanceOf(CEXISWAP) = 3e10`); attacker holds 0. |
| 1 | **Seize admin** | `CEXISWAP.initialize("HAX","HAX", attacker, attacker, attacker, attacker)` | Emits `RoleGranted(ADMIN_ROLE, attacker)` + 2 custom roles; `RoleAdminChanged` sets all role admins to `ADMIN_ROLE`; rewrites config slots 254/255/256 → attacker; `_roles` writes `0 → 1`. Attacker is now admin. |
| 2 | **Upgrade + execute** | `CEXISWAP.upgradeToAndCall(attackerImpl, exploit2.selector)` | `_authorizeUpgrade` passes (attacker is admin). Sets ERC-1967 impl slot → `attackerImpl`. Then `delegatecall`s `exploit2()`. |
| 2a | ↳ **Sweep (delegatecall)** | `exploit2()` runs *as CEXISWAP* | `USDT::balanceOf(CEXISWAP) → 3e10`; `USDT::transfer(owner, 3e10)` → emits `Transfer(CEXISWAP → owner, 30000000000)`; USDT balances slot for CEXISWAP `…ac00 → 0`, owner `0 → …ac00`. |
| 2b | ↳ **Upgrade test** | `upgradeTo(address(0))` (delegatecall, made by CEXISWAP itself) | This is the rollback test of older OpenZeppelin versions, not an attempt to hide: after an upgrade the contract asks the new code to upgrade back to the old address (here `0`), or it reverts with `ERC1967Upgrade: upgrade breaks further upgrades`. The attacker's `upgradeTo()` writes the slot as asked (`attacker → 0`), the test passes, and the slot is set to the attacker's contract again. |
| 3 | **Confirm** | `USDT.balanceOf(test) → 3e10` | `log_named_decimal_uint("Attacker USDT balance after exploit", 30000.000000)`. |

> **Note on `owner` in the PoC:** the malicious implementation forwards funds to its `owner`
> (`= msg.sender` at deploy time = the test contract), so the test's USDT balance is 30,000 after the
> run. In the live attack the destination was the attacker's EOA `0x060C…16F04`.

---

## Profit / loss accounting

| Item | Amount |
|---|---:|
| USDT held by CEXISWAP before | 30,000.000000 USDT |
| USDT swept to attacker | 30,000.000000 USDT |
| Attacker capital at risk | **0** (gas only) |
| **Net attacker profit** | **+30,000 USDT** (~$29,966) |
| **Victim loss** | **−30,000 USDT** |

The entire custodied balance was taken in a single transaction with no economic outlay.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker (Exploiter contract)"
    participant P as "CEXISWAP (UUPS)"
    participant I as "Malicious implementation"
    participant U as "USDT (0xdAC17...)"

    Note over P: Holds 30,000 USDT<br/>initialize() is unguarded

    rect rgb(255,243,224)
    Note over A,P: Step 1 — seize admin via unprotected initializer
    A->>P: initialize("HAX","HAX", attacker x4)
    P-->>P: _grantRole(ADMIN_ROLE, attacker)
    P-->>A: RoleGranted(ADMIN_ROLE), config slots -> attacker
    end

    rect rgb(255,235,238)
    Note over A,I: Step 2 — UUPS upgrade + atomic delegatecall
    A->>P: upgradeToAndCall(maliciousImpl, exploit2())
    P-->>P: _authorizeUpgrade(): onlyRole(ADMIN_ROLE) -> PASS
    P-->>P: set ERC-1967 impl slot = maliciousImpl
    P->>I: delegatecall exploit2()
    Note over I,P: runs in CEXISWAP storage#59; address(this) == CEXISWAP
    I->>U: transfer(attacker, balanceOf(CEXISWAP) = 30,000)
    U-->>A: 30,000 USDT
    P->>I: delegatecall upgradeTo(0)  (OpenZeppelin rollback test)
    I-->>P: sstore(impl slot, 0), test passes
    end

    Note over A: Net +30,000 USDT, zero capital
```

### Privilege-escalation flow

```mermaid
flowchart TD
    Start(["Attacker EOA, 0 privileges"]) --> Init["call initialize(...)<br/>(no one-shot guard)"]
    Init --> Q1{"initialize reverts?"}
    Q1 -- "yes (guarded)" --> Safe(["SAFE: takeover blocked"])
    Q1 -- "no (UNGUARDED)" --> Admin["Attacker granted ADMIN_ROLE<br/>+ custom roles"]
    Admin --> Up["call upgradeToAndCall(maliciousImpl, data)"]
    Up --> Q2{"_authorizeUpgrade:<br/>onlyRole(ADMIN_ROLE)?"}
    Q2 -- "fails" --> Safe
    Q2 -- "passes (attacker is admin)" --> Dele["CEXISWAP delegatecalls data<br/>into attacker code"]
    Dele --> Sweep["exploit2(): USDT.transfer(attacker,<br/>balanceOf(CEXISWAP))"]
    Sweep --> Drained(["CEXISWAP USDT = 0,<br/>attacker +30,000 USDT"])

    style Init fill:#fff3e0,stroke:#ef6c00
    style Q1 fill:#fff3e0,stroke:#ef6c00
    style Dele fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Sweep fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drained fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Safe fill:#c8e6c9,stroke:#2e7d32
```

### Why `delegatecall` makes upgrade authority = arbitrary code

```mermaid
flowchart LR
    subgraph Ctx["Execution context of exploit2()"]
        direction TB
        D["delegatecall from CEXISWAP"]
        S["storage = CEXISWAP storage"]
        T["address(this) = CEXISWAP (0xB8a5...E3305)"]
        B["msg.sender semantics preserved,<br/>balances/roles are CEXISWAP's"]
    end
    Adm(["Attacker holds ADMIN_ROLE"]) -->|"upgradeToAndCall"| D
    D --> S --> T --> B
    B --> Out(["USDT.transfer moves<br/>CEXISWAP's 30,000 USDT"])

    style Out fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Guard the initializer.** Mark `initialize()` with OpenZeppelin's `initializer` (or
   `reinitializer(n)`) modifier so it can run exactly once, and **call it in the same transaction as the
   deployment**. This one modifier stops the attack.
2. **Do not use an implementation contract directly.** Put a UUPS contract behind an ERC-1967 proxy, keep
   the funds in the proxy, and call `_disableInitializers()` in the implementation's constructor. If no
   upgrades are needed, use a normal constructor and drop the upgrade functions.
3. **Restrict and minimize upgrade authority.** `_authorizeUpgrade` should be gated to a
   multisig/timelock, not a role that an externally-callable `initialize()` can grant. Treat
   "who can upgrade" as the single most sensitive privilege in the system.
4. **Avoid `upgradeToAndCall` with attacker-influenceable `data`/`newImplementation`.** If post-upgrade
   initialization is needed, route it through a fixed, audited migration function — never an arbitrary
   selector chosen by the caller.
5. **Monitor `Upgraded`, `RoleGranted`, and `initialize` events** on production contracts and alert on any
   unexpected admin grant or implementation change; an `Upgraded` event followed by a balance-zeroing
   `Transfer` is the exact signature of this attack.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under a whole-project `forge test` build):

```bash
_shared/run_poc.sh 2023-09-CEXISWAP_exp --mt testExploit -vvvvv
```

- **RPC**: an Ethereum **mainnet archive** endpoint is required (the fork block 18,182,605 is from
  Sep 21, 2023). `foundry.toml` configures the `mainnet` endpoint; most public mainnet RPCs prune state
  this old and will fail with `header not found` / `missing trie node` — use an archive node.
- **Result**: `[PASS] testExploit()` with the attacker holding **30,000 USDT** afterward.

Expected tail:

```
Ran 1 test for test/CEXISWAP_exp.sol:CexiTest
[PASS] testExploit() (gas: 565125)
Logs:
  Attacker USDT balance after exploit: 30000.000000

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: Decurity — https://twitter.com/DecurityHQ/status/1704759560614126030 (CEXISWAP, Ethereum, ~$30K).*
