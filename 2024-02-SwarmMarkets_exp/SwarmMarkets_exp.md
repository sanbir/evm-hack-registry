# Swarm Markets Exploit — unwrap() Still Accepts Fake Tokens That an Earlier Attacker Registered

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/missing-state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [XToken.sol](sources/XToken_D08E24/XToken.sol) and
> [XTokenWrapper.sol](sources/XTokenWrapper_2b9dc6/contracts_token_XTokenWrapper.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$7,733 — **7,729.32 DAI** + **3.516232 USDC** drained from the `XTokenWrapper` |
| **Vulnerable contract** | `XTokenWrapper` — [`0x2b9dc65253c035Eb21778cB3898eab5A0AdA0cCe`](https://etherscan.io/address/0x2b9dc65253c035Eb21778cB3898eab5A0AdA0cCe#code), which held the DAI and USDC |
| **Fake tokens** | fake xDAI [`0xD08E245Fdb3f1504aea4056e2C71615DA7001440`](https://etherscan.io/address/0xD08E245Fdb3f1504aea4056e2C71615DA7001440#code) and fake xUSDC [`0x0a3fbF5B4cF80DB51fCAe21efe63f6a36D45d2B2`](https://etherscan.io/address/0x0a3fbF5B4cF80DB51fCAe21efe63f6a36D45d2B2#code). An attacker deployed both in January 2024; they aren't Swarm's tokens |
| **Attacker EOA** | [`0x38f68f119243adbca187e1ef64344ed475a8c69c`](https://etherscan.io/address/0x38f68f119243adbca187e1ef64344ed475a8c69c) |
| **Attacker contract** | [`0x3aa228a80f50763045bdfc45012da124bd0a6809`](https://etherscan.io/address/0x3aa228a80f50763045bdfc45012da124bd0a6809) |
| **Attack tx** | [`0xa4d7ee2ddb9db06961a17e2a5ae71743a266bcb720be138670f4a10e8dfc13e9`](https://app.blocksec.com/explorer/tx/eth/0xa4d7ee2ddb9db06961a17e2a5ae71743a266bcb720be138670f4a10e8dfc13e9) |
| **Chain / block / date** | Ethereum mainnet / fork at 19,286,456 (tx in block 19,286,457) / Feb 2024 |
| **Compiler** | `XTokenWrapper` v0.7.4 (optimizer 1 run); fake tokens v0.7.0 (optimizer off) |
| **Bug class** | Stale registration: `registerToken()` doesn't remove the old token, and `unwrap()` doesn't check that a token is the current one |

---

## TL;DR

Swarm's wrapper holds DAI and USDC and gives out matching "xTokens". In January 2024 an attacker got admin access and registered two fake xTokens that anyone can create for free. Swarm registered its real tokens again, but the wrapper never deleted the fake ones from its list. In February another account created fake xTokens and exchanged them for all the DAI and USDC that was left.

1. The attacker reads how much DAI and USDC the wrapper holds: **7,729.32 DAI** and **3.516232 USDC**
   ([output.txt:1598](output.txt), [output.txt:1607](output.txt)).
2. They create the same amounts of fake xDAI and fake xUSDC. This is free, because the fake tokens have an open `mint()`
   ([output.txt:1599](output.txt), [output.txt:1609](output.txt)).
3. They call `unwrap()` for both. The wrapper finds the fake tokens in its list, burns them and pays real DAI and USDC
   ([output.txt:1617-1625](output.txt), [output.txt:1635-1644](output.txt)).

No loan and no money were needed.

---

## Background — what the XToken system does

Swarm Markets is a trading platform. A user gives a normal token, such as DAI, to the wrapper with `wrap()` and receives
the same amount of an xToken. With `unwrap()` they get the DAI back. The wrapper keeps all the DAI.

The wrapper has two lists:

- `tokenToXToken`: for DAI, which xToken should be created?
- `xTokenToToken`: for this xToken, which token should be paid out?

An admin role can change them with `registerToken()`.

### What happened in January

This is from Swarm's [post-mortem](https://medium.com/swarm-com/swarm-markets-exploit-post-mortem-3e1a1c9d5352) and from
the chain:

- An attacker got control of an old admin contract that was left after a 2022 migration.
- They used it to call `registerToken()` and connected DAI and USDC to their own fake xTokens.
- Swarm registered its real xTokens again in block 19,084,788.

We read both lists at the block of the February attack (19,286,456):

| Question | Answer |
|---|---|
| Which xToken belongs to DAI? | `0x6ceb875d…E843`, Swarm's real one |
| What does the wrapper pay for the fake xDAI `0xD08E245F…1440`? | **DAI** |

So the first list was correct again. The second one still had the fake token.

---

## The vulnerable code

### 1. Registering a new token leaves the old one in place

```solidity
function registerToken(address _token, address _xToken) external {
    require(hasRole(REGISTRY_MANAGER_ROLE, _msgSender()), "must have registry manager role");
    ...
    tokenToXToken[_token] = _xToken;       // the old value is replaced
    xTokenToToken[_xToken] = _token;       // ⚠️ the entry of the old xToken stays
}
```
([contracts_token_XTokenWrapper.sol:71-79](sources/XTokenWrapper_2b9dc6/contracts_token_XTokenWrapper.sol#L71-L79))

### 2. `unwrap` reads only the second list

```solidity
function unwrap(address _xToken, uint256 _amount) external returns (bool) {
    address tokenAddress = xTokenToToken[_xToken];
    require(tokenAddress != address(0), "xToken is not registered");   // ⚠️ "was it ever registered?"
    require(_amount > 0, "amount to wrap should be positive");

    IXToken(_xToken).burnFrom(_msgSender(), _amount);
    ...
    IERC20(tokenAddress).safeTransfer(_msgSender(), _amount);          // real DAI
```
([contracts_token_XTokenWrapper.sol:122-138](sources/XTokenWrapper_2b9dc6/contracts_token_XTokenWrapper.sol#L122-L138))

---

## Root cause — why it was possible

**`unwrap()` accepts every xToken that was ever registered, not only the current one.** After a replacement, the old
xToken should lose its right to DAI. Nothing takes that right away.

For honest old tokens this could even be useful, because their owners still want their DAI back. But for a fake token
that anyone can create, it means free access to all the DAI.

### The open `mint()` is not Swarm's bug

The source code of the fake xDAI has a `mint()` function that anyone can call. It is easy to read this as "Swarm forgot
an access check". But an attacker deployed these contracts. The open `mint()` is there on purpose. Swarm's own xTokens
are different contracts.

### Why this happened a month later

Swarm repaired the visible part in January: new deposits used the real tokens again. The old entries were not visible in
normal use. They were removed only after the February attack, in block 19,296,325.

---

## Preconditions

- A fake xToken is still in `xTokenToToken`. It got there in January through stolen admin access.
- Anyone can create that fake token.
- The wrapper holds DAI or USDC.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Read the wrapper's DAI | 7,729.32 DAI | [output.txt:1597-1598](output.txt) |
| 2 | Create fake xDAI | 7,729.32 | [output.txt:1599-1600](output.txt) |
| 3 | Read the wrapper's USDC | 3.516232 USDC | [output.txt:1605-1607](output.txt) |
| 4 | Create fake xUSDC | 3.516232 | [output.txt:1609-1610](output.txt) |
| 5 | `unwrap(fake xDAI)`: the wrapper burns it and pays DAI | **7,729.32 DAI** | [output.txt:1617-1625](output.txt) |
| 6 | `unwrap(fake xUSDC)`: the wrapper burns it and pays USDC | **3.516232 USDC** | [output.txt:1635-1644](output.txt) |

### Profit / loss accounting

| Asset | Wrapper before | Wrapper after | Attacker |
|---|---:|---:|---:|
| DAI | 7,729.322331047062319597 | 0 | **+7,729.322331047062319597** |
| USDC | 3.516232 | 0 | **+3.516232** |

> The test prints "Attacker USDC balance after attack: 7729.32…". This line is mislabeled: it prints the DAI balance
> ([test/SwarmMarkets_exp.sol:51-52](test/SwarmMarkets_exp.sol#L51-L52)). The attacker received 3.516232 USDC.

---

## Diagrams

### From January to February

```mermaid
sequenceDiagram
    autonumber
    participant J as January attacker
    participant S as Swarm
    participant W as XTokenWrapper
    participant F as February attacker

    J->>W: register fake xDAI for DAI
    Note over W: DAI → fake xDAI<br/>fake xDAI → DAI
    S->>W: register the real xDAI again
    Note over W: DAI → real xDAI<br/>fake xDAI → DAI is still there
    F->>F: create 7,729 fake xDAI for free
    rect rgb(255,235,238)
    F->>W: unwrap(fake xDAI, 7,729)
    W->>W: is it in the list? yes
    W-->>F: 7,729 DAI
    end
```

### The check that was missing

```mermaid
flowchart TD
    A["unwrap(fake xDAI)"] --> B{"was it ever registered?"}
    B -->|"yes: fake xDAI → DAI"| C["deployed code: pay 7,729 DAI"]
    B -->|"yes"| D{"is it the current xToken for DAI?"}
    D -->|"no: DAI → real xDAI"| E["fixed code: reject"]

    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Check that the token is the current one.** In `unwrap()`, require `tokenToXToken[token] == xToken`.
2. **Delete the old entry when you replace a token.** If honest users may still hold the old token, give them a separate
   way to exchange it, with a limit.
3. **After an incident, undo every change that the attacker made.** List all storage they changed and compare it with the
   state before. Checking that the product works again is not enough.
4. **Remove admin contracts that nobody uses.** The January attack started with one that was forgotten after a migration.

---

## Fix

**Only redeem the xToken currently registered for the underlying.** `XTokenWrapper.unwrap()` now
also requires `tokenToXToken[tokenAddress] == _xToken`: an xToken is redeemable only while the
underlying still points back to it. One line changes; storage layout, events and the external
interface are untouched.

```diff
     function unwrap(address _xToken, uint256 _amount) external returns (bool) {
         address tokenAddress = xTokenToToken[_xToken];
-        require(tokenAddress != address(0), "xToken is not registered");
+        require(tokenAddress != address(0) && tokenToXToken[tokenAddress] == _xToken, "xToken is not registered");
         require(_amount > 0, "amount to wrap should be positive");
```

**Why it stops the exploit.** The attack does not need the wrapper to mint anything; it needs
`unwrap()` to accept the two fake xTokens. At the fork block `xTokenToToken[0xD08E…1440]` is still
DAI and `xTokenToToken[0x0a3f…d2B2]` is still USDC, left over from the January takeover, while
`tokenToXToken[DAI]` and `tokenToXToken[USDC]` already point to Swarm's real xTokens again. With
the patch the first `unwrap(0xD08E…1440, 7,729.32e18)` reverts with "xToken is not registered"
before anything is burned or paid, so the whole transaction reverts and the wrapper keeps its
7,729.322331047062319597 DAI and 3.516232 USDC. The free `mint()` on the fake tokens still
succeeds, but nothing can redeem the result.

**Provenance.** From Swarm's [post-mortem](https://medium.com/swarm-com/swarm-markets-exploit-post-mortem-3e1a1c9d5352)
and the on-chain record. The two `XToken` contracts
with the public `mint()` are not Swarm's tokens: both were deployed on 25 Jan 2024 (blocks
19,081,459 and 19,081,795) by the January attacker `0x959e2cc5…560e`, who holds their admin role.
Per the post-mortem, that attacker had taken over a Proxy Admin left from a 2022 vendor
migration, upgraded a proxy that held `REGISTRY_MANAGER_ROLE` on the wrapper, and called
`registerToken()` to point DAI, USDC, WETH and SMT at those fake xTokens; Swarm describes it as
not a smart-contract breach. Swarm re-registered its real xTokens in block 19,084,788, but
`registerToken()` only writes the new pair and never clears `xTokenToToken` for the xToken it
replaces, so the fake xTokens stayed redeemable. This PoC (22 Feb, block 19,286,457, a different
EOA) redeems through those stale entries. Swarm's response was operational: in block 19,296,325
it called `registerToken(0x…0001, fake)` for both fake xTokens, overwriting the stale entries. The
one-line check in `unwrap()` is ours; it removes the stale-registration cause in code. One
consequence: after an underlying is re-registered, holders of the replaced xToken can no longer
unwrap it, which is what Swarm's overwrite also did for the fake xTokens. The leaked Proxy Admin
itself is a key-management failure and has no code fix.

**Verified with Foundry.** The patched source ([patch/src/contracts/token/XTokenWrapper.sol](patch/src/contracts/token/XTokenWrapper.sol))
is compiled with the on-chain contract's exact compiler settings (v0.7.4, optimizer 1 run; the
unmodified source reproduces the deployed bytecode) and etched over the live wrapper at the fork block
([patch/runtime/](patch/runtime/0x2b9dc65253c035eb21778cb3898eab5a0ada0cce.hex)).
[test/SwarmMarkets_patch.sol](test/SwarmMarkets_patch.sol) runs the same attack against both
versions. `anvil_state.json` holds only the storage slots the original attack touched, so the test
first stores the mainnet values of `tokenToXToken[DAI]` and `tokenToXToken[USDC]` (unchanged
from block 19,084,788 to 19,296,325).

```bash
_shared/run_poc.sh 2024-02-SwarmMarkets_exp --match-path test/SwarmMarkets_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_wrapperDrained` (control, original code) | PASS: attacker takes 7,729.322331047062319597 DAI and 3.516232 USDC; wrapper left with 0 of each |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with "xToken is not registered"; wrapper keeps 7,729.322331047062319597 DAI and 3.516232 USDC, attacker gets 0 |
| `test_patched_staleXTokensRejected` | PASS: unwrapping the fake xUSDC on its own also reverts |
| `test_patched_wrapUnwrapAndReRegistration` (functionality) | PASS: a registered xToken wraps and unwraps DAI 1:1; after DAI is re-registered to a new xToken, the old one reverts and the new one unwraps 1:1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wrapper. "Go to the fix" jumps to the check in `unwrap()` that
rejects the fake xDAI.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2024-02-SwarmMarkets_exp -vvvvv
```

- RPC: an Ethereum **archive** endpoint is required (the fork is pinned at block `19,286,456`).
- Result: `[PASS] testExploit()`; the attacker's DAI balance goes from `0` to `7,729.322331047062319597`.

Expected tail:

```
Ran 1 test for test/SwarmMarkets_exp.sol:ContractTest
[PASS] testExploit() (gas: 157799)

  Attacker DAI balance before attack:: 0.000000000000000000
  Attacker USDC balance before attack:: 0.000000000000000000
  Attacker DAI balance after attack:: 7729.322331047062319597
  Attacker USDC balance after attack:: 7729.322331047062319597

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

(The two "USDC" log lines are mislabeled in the PoC and actually print the DAI balance; the real USDC
drained is `3.516232` USDC, visible in the `XTOKEN2.mint` / `USDC.transfer` trace calls.)

---

*Reference: SlowMist / DeFiHackLabs — Swarm Markets (XToken) access-control exploit, Ethereum, Feb 2024, ~$7.7K.*
