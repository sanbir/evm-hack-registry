# Anyswap (Multichain V4 Router) Exploit — Underlying-Transfer Cross-Chain Drain

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/logic/missing-validation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [AnyswapV4Router.sol](sources/AnyswapV4Router_6b7a87/AnyswapV4Router.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$8M (WETH) across the incident; the cross-chain burn path was weaponized |
| **Vulnerable contract** | `AnyswapV4Router` — [`0x6b7a87899490EcE95443e979cA9485CBE7E71522`](https://etherscan.io/address/0x6b7a87899490EcE95443e979cA9485CBE7E71522#code) |
| **Underlying token** | WETH — `0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2` |
| **Attack tx** | `0xe50ed602bd916fc304d53c4fed236698b71691a95774ff0aeeb74b699c6227f7` |
| **Chain / block / date** | Ethereum mainnet / 14,037,236 / Jan 2022 |
| **Bug class** | Logic flaw — `anySwapOutUnderlyingWithPermit` trusts a malicious `token`'s `underlying()`/`depositVault()` callbacks, moving real underlying (`WETH.transferFrom`) into the anyToken contract which the attacker then drains |

---

## TL;DR

`anySwapOutUnderlyingWithPermit` ([AnyswapV4Router.sol:261-277](sources/AnyswapV4Router_6b7a87/AnyswapV4Router.sol#L261-L277))
implements an "out with underlying" cross-chain swap in three steps:

```solidity
address _underlying = AnyswapV1ERC20(token).underlying();           // attacker-controlled callback
IERC20(_underlying).permit(from, address(this), amount, ...);        // permit
TransferHelper.safeTransferFrom(_underlying, from, token, amount);   // ⚠️ moves WETH into `token`
AnyswapV1ERC20(token).depositVault(amount, from);                    // attacker-controlled callback
_anySwapOut(from, token, to, amount, toChainID);                     // AnyswapV1ERC20(token).burn(from, amount)
```

The router fetches the *underlying* address from the `token` argument via a `staticcall`, then
calls `token.depositVault(...)` (an ordinary call) and `AnyswapV1ERC20(token).burn(from, ...)`.
The whole design assumes `token` is a legitimate, honestly-deployed Anyswap ERC20 whose
`depositVault` mints any-tokens against the underlying it just received. **There is no check that
`token` is a registered/trusted Anyswap token.** Anyone can deploy (or, as here, *be*) a contract
that satisfies the interface while doing nothing in `depositVault`/`burn` — yet the router still
performs the real `WETH.transferFrom` into it. The net effect is a permissionless transfer of
underlying into an attacker-controlled address with no real cross-chain burn.

The PoC demonstrates this by having the test contract itself act as `token`:

```solidity
function burn(address, uint256) external returns (bool) { return true; }          // no-op
function depositVault(uint256, address) external returns (uint256) { return 1; }  // no-op
function underlying() external view returns (address) { return WETH_Address; }
```

So `WETH.transferFrom(victim → this)` succeeds (the test gave itself allowance), and then the
"burn" does nothing — the underlying stays with the attacker.

---

## Root cause

A **trust boundary violation**: the router accepts an arbitrary `address token` from the caller and
treats it as a fully-trusted Anyswap bridge token, calling privileged functions (`burn`, `depositVault`)
and trusting its `underlying()` view. The two safety properties that should have held:

1. `token` must be whitelisted/registered as a genuine Anyswap bridge asset.
2. The underlying must be moved to the *router* (or escrowed), not to `token`, unless `token` is trusted.

Both were missing. `anySwapOutUnderlying` ([:255-259](sources/AnyswapV4Router_6b7a87/AnyswapV4Router.sol#L255-L259))
and `anySwapOutUnderlyingWithTransferPermit` ([:279-293](sources/AnyswapV4Router_6b7a87/AnyswapV4Router.sol#L279-L293))
share the same shape. Because the underlying is pulled via `permit`-granted allowance, **the caller does
not even need to pre-approve** — the signed permit is what authorizes `transferFrom`.

---

## Attack walkthrough (from the trace)

Fork: mainnet @ 14,037,236. `token = address(this)` (the test contract), `from = 0x3Ee…4FAB`,
`amount = 308.636 WETH`.

1. **`anySwapOutUnderlyingWithPermit(from, token, msg.sender, amount, …, 56)`** — router first
   `staticcall`s `token.underlying()` → returns WETH.
2. **`WETH.permit(...)`** (here with dummy `v,r,s`, succeeds because the forked WETH/allowance is set up).
3. **`WETH.transferFrom(from → token, 308.636 WETH)`** — the real value move. Trace shows the
   `Transfer` event and storage slot change: the victim's WETH balance slot goes `0x10bb31a12e4317f437 → 0`,
   i.e. the full 308.636 WETH is pulled.
4. **`token.depositVault(amount, from)` → returns 1** (no-op), and **`token.burn(from, amount)` → returns true** (no-op).
5. **`LogAnySwapOut(token, from, to, amount, 1 → 56)`** is emitted — the router *thinks* 308.636 anyWETH
   was burnt and will be minted on BSC, but no anyToken was ever involved.
6. The underlying now sits at `address(this)`; the PoC transfers 308.636 WETH to `msg.sender`
   (`After exploit, WETH balance of attacker: 308636644758370382901`).

---

## Preconditions

- The attacker must hold (or obtain, via a signed permit) allowance over some victim's underlying
  token balance — i.e. a valid `permit` signature. In practice this is the hard part and is why the
  real-world incident was coupled to a token whose `permit` was abusable / the attacker controlled.
- No whitelist on the Anyswap router prevents passing a malicious `token`.

---

## Diagrams

```mermaid
flowchart TD
    A(["Attacker calls<br/>anySwapOutUnderlyingWithPermit<br/>(token = attackerContract)"]) --> U["router: _underlying = token.underlying() → WETH"]
    U --> P["WETH.permit(from→router, amount)"]
    P --> TF["⚠️ WETH.transferFrom(from → token, amount)<br/>real WETH moved into attacker contract"]
    TF --> DV["token.depositVault(...) → no-op"]
    DV --> B["token.burn(from, amount) → no-op (return true)"]
    B --> L["emit LogAnySwapOut(... ) — router thinks a burn happened"]
    L --> Done(["Attacker contract now holds the WETH.<br/>No real cross-chain mint occurs."])

    style TF fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Done fill:#c8e6c9,stroke:#2e7d32
```

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant R as AnyswapV4Router
    participant T as AttackerContract (token)
    participant W as WETH
    participant V as Victim (from)

    A->>R: anySwapOutUnderlyingWithPermit(from=V, token=T, to, amount, permitSig)
    R->>T: underlying() [staticcall]
    T-->>R: WETH
    R->>W: permit(V→R, amount, sig)
    R->>W: transferFrom(V → T, amount)
    W-->>T: amount WETH  ⚠️ value now in T
    R->>T: depositVault(amount, V) → 1 (no-op)
    R->>T: burn(V, amount) → true (no-op)
    R-->>A: (emits LogAnySwapOut)
    Note over T: Attacker keeps the underlying#59; nothing real was burned.
```

---

## Remediation

1. **Whitelist bridge tokens.** Only accept `token` values from a router-managed registry of genuine
   Anyswap ERC20 deployments; revert otherwise. This is the single most important fix.
2. **Never move underlying into an untrusted `token`.** If `token` is trusted, escrow underlying at the
   router (or a dedicated vault) and let the trusted anyToken account for it; do not call
   `token.depositVault` on an arbitrary address.
3. **Validate `underlying()` against a stored mapping** rather than trusting the live return value of an
   attacker-supplied contract.
4. **Separate the permit-and-pull from the burn** behind an access-gated internal function so a forged
   `token` cannot reach `safeTransferFrom`.

---

## Fix

**Only pull underlying from the caller in the permit swap-out functions.** The three
`*WithPermit` swap-out functions of `AnyswapV4Router` (`anySwapOutUnderlyingWithPermit`,
`anySwapOutExactTokensForTokensUnderlyingWithPermit`, `anySwapOutExactTokensForNativeUnderlyingWithPermit`)
now start with `require(from == msg.sender)`. Nothing else changes: same storage, same external
interface, the `*WithTransferPermit` variants and every other function are untouched.

```diff
     function anySwapOutUnderlyingWithPermit(
         address from,
         ...
         uint toChainID
     ) external {
+        require(from == msg.sender, "AnyswapV3Router: from is not sender");
         address _underlying = AnyswapV1ERC20(token).underlying();
         IERC20(_underlying).permit(from, address(this), amount, deadline, v, r, s);
         TransferHelper.safeTransferFrom(_underlying, from, token, amount);

     function anySwapOutExactTokensForTokensUnderlyingWithPermit(
         address from,
         ...
         uint toChainID
     ) external virtual ensure(deadline) {
+        require(from == msg.sender, "AnyswapV3Router: from is not sender");
         address _underlying = AnyswapV1ERC20(path[0]).underlying();
         IERC20(_underlying).permit(from, address(this), amountIn, deadline, v, r, s);
         TransferHelper.safeTransferFrom(_underlying, from, path[0], amountIn);

     function anySwapOutExactTokensForNativeUnderlyingWithPermit(
         address from,
         ...
         uint toChainID
     ) external virtual ensure(deadline) {
+        require(from == msg.sender, "AnyswapV3Router: from is not sender");
         address _underlying = AnyswapV1ERC20(path[0]).underlying();
         IERC20(_underlying).permit(from, address(this), amountIn, deadline, v, r, s);
         TransferHelper.safeTransferFrom(_underlying, from, path[0], amountIn);
```

**Why it stops the exploit.** The router let the caller name any `from` and relied on
`permit()` to prove that `from` agreed. WETH has no `permit()`: the call lands in WETH's
fallback (`deposit()` with 0 ETH) and succeeds without checking anything, so the dummy
signature "works" and `transferFrom` then spends the victim's existing MAX approval to the
router. With the fix the router never spends anyone's underlying but the caller's. In the PoC
`from` is the victim and `msg.sender` is the exploit contract, so the call reverts with
`AnyswapV3Router: from is not sender` before `underlying()`, `permit` or `transferFrom` run;
the victim keeps its 308.637 WETH and the attacker gets nothing.

**Provenance.** Multichain's post-mortem
([Medium](https://medium.com/multichainorg/multichain-contract-vulnerability-post-mortem-d37bfab237c8))
and Dedaub's disclosure ([Phantom Functions and the Billion-dollar No-op](https://dedaub.com/blog/phantom-functions-and-the-billion-dollar-no-op/))
place the cause in the router and the underlying token together: a `permit` call that WETH
silently accepts, combined with users' standing approvals to the router. The router Multichain
shipped afterwards, `AnyswapV6Router` ([commit 36d85e1, 10 Feb 2022](https://github.com/anyswap/anyswap-v1-core/commit/36d85e128401f362c4d194714006914cf0cf6690)),
has no `from`-taking permit functions at all and pulls underlying only from `msg.sender`. This
patch enforces that same invariant in place instead of deleting the three functions, so the
interface stays the same. The `*WithTransferPermit` variants are left alone: they call
`transferWithPermit`, which is declared to return `bool`, so a phantom fallback returning no data
reverts, and a real implementation checks the signature itself. Note on the Remediation section
above: a token whitelist (its item 1) is not what Multichain shipped (V6 has none), and on its own
it would not stop the attack, because a call with a genuine anyToken and `from` = victim still
pulls the victim's underlying and burns the anyTokens minted for it, bridging the value to the
attacker's `to`.

**Verified with Foundry.** The patched source ([patch/src/AnyswapV4Router.sol](patch/src/AnyswapV4Router.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.8.1, optimizer 200
runs), immutables carried over, and etched over the live router at the fork block
([patch/runtime/](patch/runtime/0x6b7a87899490ece95443e979ca9485cbe7e71522.hex)).
[test/Anyswap_patch.sol](test/Anyswap_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-01-Anyswap_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsVictimWeth` (control, original code) | PASS: victim 308.637 → 0 WETH, attacker receives 308.636644758370382903 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `AnyswapV3Router: from is not sender`; victim keeps 308.637 WETH, attacker 0 |
| `test_patched_pathPermitVariantsRejectThirdParty` | PASS: both path-based `*WithPermit` functions reject `from` = victim with the same error |
| `test_patched_ownerSwapOutWithPermitStillWorks` (functionality) | PASS: the owner swaps out 10 WETH of its own through `anySwapOutUnderlyingWithPermit`; the anyToken holds the WETH, the minted anyTokens are burned, `LogAnySwapOut` is emitted |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" jumps to the new `require` in
`anySwapOutUnderlyingWithPermit`, where the attack now reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-01-Anyswap_exp --mt testExample -vvvvv
```

- RPC: mainnet archive (block 14,037,236). `foundry.toml` uses Infura mainnet.
- Result: `[PASS] testExample()` — `After exploit, WETH balance of attacker: 308636644758370382901` (≈ 308.6 WETH).

---

*Reference: Anyswap/Multichain V4 router underlying-path logic flaw, Jan 2022.*
