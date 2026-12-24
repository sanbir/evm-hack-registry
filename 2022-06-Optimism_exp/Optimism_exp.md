# Optimism (Wintermute) Exploit — 20M OP Were Sent to an Address That Didn't Exist Yet, and the Attacker Created It First

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/bridge/replay

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served offline from a local `anvil_state.json`
> (`createSelectFork` points at `http://127.0.0.1:8550`, an Anvil alias for the Optimism fork).
> Full verbose trace: [output.txt](output.txt). Verified source:
> [ProxyFactory.sol](sources/ProxyFactory_76E2cF/ProxyFactory.sol) (the factory) and
> [Proxy.sol](sources/Proxy_4f3a12/Proxy.sol) (the proxies that it creates).

---

## Key info

| | |
|---|---|
| **Loss** | 20,000,000 [OP](https://optimistic.etherscan.io/token/0x4200000000000000000000000000000000000042) came under the attacker's control. The attacker sold about 1 million of them at first. |
| **Vulnerable contract** | Safe `ProxyFactory` 1.1.1, function `createProxy()` — [`0x76E2cFc1F5Fa8F6a5b3fC4c8F4788F0116861F9B`](https://optimistic.etherscan.io/address/0x76E2cFc1F5Fa8F6a5b3fC4c8F4788F0116861F9B) ([ProxyFactory.sol:71-82](sources/ProxyFactory_76E2cF/ProxyFactory.sol#L71-L82)) |
| **Address with the money** | [`0x4f3a120E72C76c22ae802D129F599BFDbc31cb81`](https://optimistic.etherscan.io/address/0x4f3a120E72C76c22ae802D129F599BFDbc31cb81) — Wintermute's Safe on Ethereum; **empty** on Optimism before the attack |
| **Logic contract used by the attacker** | [`0xE7145dd6287AE53326347f3A6694fCf2954bcD8A`](https://optimistic.etherscan.io/address/0xE7145dd6287AE53326347f3A6694fCf2954bcD8A) — passed as `masterCopy`; not a Safe |
| **Victim** | Wintermute, a market maker that had received the tokens as a loan from the Optimism Foundation |
| **Date** | June 5, 2022 |
| **Chain / block / date** | Optimism / **10,607,735** / 2022-06-05 (the fork block the PoC pins). |
| **Compiler / optimizer** | `Proxy` and `ProxyFactory`: Solidity **v0.5.14+commit.01f1aaa4**, optimizer **disabled** ([ProxyFactory _meta.json](sources/ProxyFactory_76E2cF/_meta.json)) |
| **Bug class** | Address takeover: the address of a contract made with `CREATE` depends only on the factory and a counter, so anyone can create it on another chain |

---

## TL;DR

Wintermute, a trading company, had a wallet on Ethereum: a Safe, which is a smart contract. The Optimism Foundation wanted to
lend them 20 million OP. Wintermute gave the address of this wallet. **But the wallet existed only on Ethereum.** On
Optimism there was nothing at this address, so nobody could use the tokens. The attacker found a way to create a
contract at exactly this address, a contract that obeyed **them**. After that the 20 million OP were theirs.

Why was this possible? The wallet was made by a factory contract. A factory gives each new contract an address that depends
on two things only: the address of the factory and **how many contracts it has made before**. It doesn't matter who asks.

1. The attacker repeats the old transactions that had created the factory on Ethereum. Now the same factory exists at the
   same address on Optimism.
2. They ask the factory for a new contract again and again. Each one gets the next address in the list.
3. In this reproduction the counter goes from 8,749 to 8,884. The **136th** new contract gets the address
   `0x4f3a120E…cb81` ([output.txt:141](output.txt), [output.txt:1771](output.txt)).
4. The attacker had told the factory to use **their own contract** as the logic of every new proxy. So they control the
   contract at Wintermute's address, and they take the tokens.

The reproduction shows the takeover of the address. It doesn't move the OP tokens.

---

## Background — what Optimism / Wintermute / the Gnosis Safe proxy does

**Safe** (called Gnosis Safe at the time) is a wallet that needs several signatures. To save gas, each wallet is a tiny
**proxy**. The proxy stores the address of a logic contract (`masterCopy`) and forwards every call to it
([Proxy.sol:30-44](sources/Proxy_4f3a12/Proxy.sol#L30-L44)). Who chooses the `masterCopy` decides what the wallet does.

**A `ProxyFactory` creates these proxies.** Version 1.1.1 had two ways:

| Function | How the address is calculated |
|---|---|
| `createProxy()` | `CREATE`: factory address + counter (nonce) |
| `createProxyWithNonce()` | `CREATE2`: factory address + salt + **setup data** + code |

**An address on two chains.** For a normal account, the same key works on every chain, so the same address belongs to the same
person. For a contract this isn't true. Someone must first create the contract on the second chain. Wintermute's Safe was
created in 2020 with `createProxy()`.

**Old transactions can be repeated.** The transaction that had created the factory on Ethereum was signed without a chain
number (before the standard EIP-155). Such a transaction is valid on every chain, and anyone can send it.

---

## The vulnerable code

```solidity
function createProxy(address masterCopy, bytes memory data)
    public                                        // ⚠️ anyone can call it
    returns (Proxy proxy)
{
    proxy = new Proxy(masterCopy);                // ⚠️ CREATE: the address ignores masterCopy, data and the caller
    if (data.length > 0)
        // solium-disable-next-line security/no-inline-assembly
        assembly {
            if eq(call(gas, proxy, 0, add(data, 0x20), mload(data), 0, 0), 0) { revert(0, 0) }
        }
    emit ProxyCreation(proxy);
}
```
([ProxyFactory.sol:71-82](sources/ProxyFactory_76E2cF/ProxyFactory.sol#L71-L82))

The new proxy works for the address that the caller gives as `masterCopy`. The factory doesn't check it, and the new
address doesn't show it.

---

## Root cause — why it was possible

**The address said nothing about who controls it.** Three facts came together:

1. **The tokens were sent to an address without a contract.** Wintermute gave an address that they controlled only on Ethereum.
   They wrote later that this was their mistake.
2. **The factory could be copied to Optimism** by anyone, at the same address.
3. **`CREATE` addresses can be taken by anyone.** The attacker didn't need Wintermute's keys or settings. They only had to
   count to the right number.

With `CREATE2`, as in `createProxyWithNonce()`, the third fact is false. The address contains a hash of the setup data. If the
attacker changes the owner, the address changes too. If they don't change it, the wallet belongs to Wintermute.

### What is not the cause

- **A wallet without an owner.** An older version of this page said that Wintermute's proxy already existed on Optimism and
  that somebody forgot to call `setup()`. This is wrong. In the fork state, `0x4f3a120E…cb81` has no code before the
  attack.
- **A lost message between Ethereum and Optimism.** There was no such message.
- **A race.** The tokens had been at the address for days. The attacker was faster than Wintermute's repair, not faster than
  a transaction.
- **A stolen key.** All signatures of Wintermute stayed safe.
- **The official Safe logic.** The contract `0xE7145dd6…` isn't a Safe. Its code has `owner()` and `multicall()`, but not the
  Safe functions `setup()` and `execTransaction()`. A public analysis also says that the attacker passed their own contract
  as `masterCopy` ([TechFlow](https://www.techflowpost.com/en-US/article/10239)).

---

## Preconditions

- Tokens lie at an address that has no contract on this chain.
- The contract with this address was created with `CREATE` on another chain.
- The attacker can get the same creator address on the new chain. Here a repeated old transaction was enough.
- The counter of the creator hasn't passed the right number yet.

---

## Attack walkthrough (with on-chain numbers from the trace)

The test contains only the search for the address. It starts when the factory already exists on Optimism.

| # | Step | Detail | Trace |
|---|---|---|---|
| 0 | Fork of Optimism at block 10,607,735 | `0x4f3a120E…cb81` has no code; the factory's counter is 8,749 | [output.txt:145](output.txt) |
| 1 | First `createProxy(0xE7145dd6…, "0x")` | new proxy at `0x632664ee…9B16`, a wrong address | [output.txt:149-161](output.txt) |
| 2 | 134 more calls | 134 more wrong addresses | [output.txt:8-140](output.txt) |
| 3 | **Call 136, counter 8,884** | new proxy at **`0x4f3a120E…cb81`** | [output.txt:1771](output.txt) |
| 4 | The proxy stores its logic contract | slot 0 = `0xe7145dd6…` | [output.txt:1773](output.txt) |
| 5 | The loop stops | — | [output.txt:1782](output.txt) |

All 136 calls together cost 12.9 million gas ([output.txt:4](output.txt)). Then the attacker's logic contract can send the OP
tokens away. This last step isn't in the test.

Analyses of the real attack: [SlowMist](https://slowmist.medium.com/slowmist-key-to-the-theft-of-20-million-op-tokens-transaction-replay-490baaf45f26),
[rekt.news](https://rekt.news/wintermute-rekt).

---

## Diagrams

### Sequence of the takeover

```mermaid
sequenceDiagram
    autonumber
    participant O as Optimism Foundation
    participant X as Address 0x4f3a...cb81
    participant A as Attacker
    participant F as Safe ProxyFactory

    O->>X: send 20,000,000 OP
    Note over X: no contract here on Optimism
    A->>F: repeat the old transaction, the factory now exists here too
    loop until the address is right
        A->>F: createProxy(attacker's logic contract)
        F-->>A: contract at the next address
    end
    rect rgb(255,235,238)
    F->>X: call 136 creates a proxy here
    end
    A->>X: use it as the owner
    X-->>A: 20,000,000 OP
```

### Two ways to calculate an address

```mermaid
flowchart TD
    Q["Attacker asks the factory<br/>for a wallet with another owner"]
    Q --> C["createProxy: CREATE<br/>factory + counter"]
    Q --> D["createProxyWithNonce: CREATE2<br/>factory + salt + setup data"]
    C --> C1["Same address as Wintermute's Safe"]
    D --> D1["Another address,<br/>because the owner is different"]

    style C fill:#fff3e0,stroke:#ef6c00
    style C1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style D1 fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **Block 10,607,735**: a moment when the factory exists on Optimism, but the target address is still empty.
- **136 calls**: the factory's counter is 8,749 at this block, and Wintermute's Safe was made with counter 8,884 on Ethereum.
  8,884 − 8,749 + 1 = 136.
- **`"0x"` as `data`**: in Solidity this is a text with two characters, so its length is 2, not 0. The factory therefore makes
  one extra call to the new proxy. This call does nothing important ([output.txt:1775-1777](output.txt)).

---

## Remediation

1. **Before you send money to a contract address on another chain, check that the contract exists there and who owns it.** A
   small test transfer isn't enough: tokens also arrive at an empty address. The receiver must send something **back**.
2. **Create wallets with `CREATE2` and put the owners into the address.** This is `createProxyWithNonce()`. Safe removed
   `createProxy()` in version 1.4.0.
3. **Sign with a chain number (EIP-155).** Then nobody can repeat the transaction on another chain.
4. **If you have a contract wallet on one chain, create it on the other chains too** before you publish the address.

---

## Fix

**Remove the CREATE-based createProxy from the proxy factory.** The Gnosis Safe `ProxyFactory`
1.1.1 loses `createProxy`, the one method that deployed proxies with plain `CREATE`. The
remaining deploy paths, `createProxyWithNonce` and `createProxyWithCallback`, use `CREATE2` with
a salt that hashes the initializer, so a proxy's address is bound to its setup data. Nothing else
changes: the factory has no storage, and every other function and the `ProxyCreation` event stay
as they were. This is the change Safe shipped in v1.4.0
([changelog](https://github.com/safe-global/safe-smart-account/blob/main/CHANGELOG.md)).

```diff
     event ProxyCreation(Proxy proxy);
 
-    /// @dev Allows to create new proxy contact and execute a message call to the new proxy within one transaction.
-    /// @param masterCopy Address of master copy.
-    /// @param data Payload for message call sent to new proxy contract.
-    function createProxy(address masterCopy, bytes memory data)
-        public
-        returns (Proxy proxy)
-    {
-        proxy = new Proxy(masterCopy);
-        if (data.length > 0)
-            // solium-disable-next-line security/no-inline-assembly
-            assembly {
-                if eq(call(gas, proxy, 0, add(data, 0x20), mload(data), 0, 0), 0) { revert(0, 0) }
-            }
-        emit ProxyCreation(proxy);
-    }
-
     /// @dev Allows to retrieve the runtime code of a deployed Proxy. This can be used to check that the expected Proxy was deployed.
```

**Why it stops the exploit.** With `CREATE`, the address of each new proxy depends only on the
factory's address and nonce, not on who calls or how the proxy is set up. The loop walks the
replayed factory's nonce from 8749 to 8884, and the 136th proxy lands on
`0x4f3a120E72C76c22ae802D129F599BFDbc31cb81` with a `masterCopy` and setup of the caller's
choosing. On the patched factory the first `createProxy` call matches no function and reverts with
empty data: no proxy is created, the nonce stays at 8749 and Wintermute's address stays empty.
A `CREATE2` deployment can only reach an address whose salt commits to the same initializer, so
an outsider with a different setup gets a different address.

**Provenance.** Safe v1.4.0 removed `createProxy` because, in its changelog's words, CREATE "is
not counterfactual for a specific deployment" and it "caused user errors and lost/stuck funds".
The patch applies only that removal to the factory used in the attack; v1.4.0 also added
`createChainSpecificProxyWithNonce` (chain id in the salt), which this attack does not need.
The incident analyses ([rekt.news](https://rekt.news/wintermute-rekt),
[Wintermute's message](https://gov.optimism.io/t/message-to-optimism-community-from-wintermute/2595))
describe the starting point: Wintermute's
Safe existed only on Ethereum mainnet, where it had been created in 2020 with this
`CREATE`-based factory. The 20M OP went to that address on Optimism, where no contract had
been deployed yet; the PoC test itself notes the address is still empty at the fork block. The
factory's deployment transaction was replayed on Optimism, which put the same factory at the
same address, and the attacker then deployed proxies through it in batches until the nonce
reached Wintermute's address, setting itself as owner. There was no deployed but uninitialised
Wintermute proxy and no failed L1→L2 `setup()` message.

**Verified with Foundry.** The patched source ([patch/src/ProxyFactory.sol](patch/src/ProxyFactory.sol))
is compiled with the on-chain factory's exact compiler settings (v0.5.14, optimizer off) and
etched over the factory at the fork block
([patch/runtime/](patch/runtime/0x76e2cfc1f5fa8f6a5b3fc4c8f4788f0116861f9b.hex)).
[test/Optimism_patch.sol](test/Optimism_patch.sol) runs the PoC's loop against both versions:

```bash
_shared/run_poc.sh 2022-06-Optimism_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_victimAddressTaken` (control, original code) | PASS: 136 `createProxy` calls, factory nonce 8749 → 8885, 170 bytes of proxy code at Wintermute's address |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the first call reverts with empty data, factory nonce stays 8749, 0 bytes of code at Wintermute's address |
| `test_patched_createProxyWithNonceBindsInitializer` (functionality) | PASS: `createProxyWithNonce` deploys and initialises a proxy at the predicted CREATE2 address; the same salt with another owner gives a different address, and replaying the first deployment reverts with `Create2 call failed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops where the first `createProxy` call
finds no matching function and reverts.

---

## How to reproduce

The PoC runs fully offline via the shared harness — the Optimism fork is served from a local
`anvil_state.json`, and `createSelectFork` points at `http://127.0.0.1:8550`
([test/Optimism_exp.sol#L17](test/Optimism_exp.sol#L17)):

```bash
_shared/run_poc.sh 2022-06-Optimism_exp --mt testExploit -vvvvv
```

- **RPC:** none required at run time — the Anvil state is local. `foundry.toml` sets
  `evm_version = 'cancun'` and `fs_permissions` read-only ([foundry.toml](foundry.toml)).
- **EVM:** `cancun`. The PoC test is `pragma 0.8.10`; the on-chain victim code is v0.5.14 (optimizer
  off, runs 200) — but the PoC never recompiles the victim, it forks it.
- **Test function:** `testExploit` (the only `test*` function in
  [test/Optimism_exp.sol](test/Optimism_exp.sol)).
- **What success looks like:** `[PASS] testExploit()` and the loop emitting 136
  `Created Wintermute contract` log lines, the last of which is the victim address. Expected tail:

```
  ├─ [91034] ProxyFactory::createProxy(0xE7145dd6287AE53326347f3A6694fCf2954bcD8A, 0x3078)
  │   ├─ [56409] → new <unknown>@0x4f3a120E72C76c22ae802D129F599BFDbc31cb81
  │   │   ├─  storage changes:
  │   │   │   @ 0: 0 → 0x000000000000000000000000e7145dd6287ae53326347f3a6694fcf2954bcd8a
  │   │   └─ ← [Return] 170 bytes of code
  │   ├─ emit ProxyCreation(proxy: 0x4f3a120E72C76c22ae802D129F599BFDbc31cb81)
  │   └─ ← [Return] 0x4f3a120E72C76c22ae802D129F599BFDbc31cb81
  ├─ emit log_named_address(key: "Created Wintermute contract", val: 0x4f3a120E72C76c22ae802D129F599BFDbc31cb81)
  ├─  storage changes:
  │   @ 32: 0 → 0x0000000000000000000000004f3a120e72c76c22ae802d129f599bfdbc31cb81
  └─ ← [Stop]

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 41.87s (40.53s CPU time)
```

(The `[PASS]` header is `[PASS] testExploit() (gas: 12941133)` at [output.txt:4](output.txt).)

---

*Reference: Wintermute uninitialised Gnosis Safe proxy takeover on Optimism, June 2022 — 20M OP market-making grant. Background: Optimism Foundation grant announcement and Wintermute post-incident disclosure of the 20M OP loss.*
