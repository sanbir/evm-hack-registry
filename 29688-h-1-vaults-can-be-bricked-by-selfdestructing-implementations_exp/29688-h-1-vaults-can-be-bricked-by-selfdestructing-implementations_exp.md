# Rio Vesting Escrow — vaults can be bricked by selfdestruct()ing implementations

> **Vulnerability classes:** vuln/access-control/forgeable-immutable-args · vuln/logic/delegatecall-target-confusion · vuln/loss-of-funds/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp.sol](test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any caller can self-destruct the SHARED VestingEscrow implementation that every escrow "clone" delegatecalls, permanently bricking every vault and freezing vested-but-unwithdrawn tokens |
| **Protocol** | [Rio Vesting Escrow](https://github.com/rio-org/rio-vesting-escrow) — clone-with-immutable-args vesting/voting escrow |
| **Vulnerable code** | `VestingEscrow.vote()` — delegatecalls a target resolved from `factory()`/`recipient()`, both read from a caller-forgeable calldata tail |
| **Bug class** | Trusting "immutable" args that are actually just calldata a caller controls when calling the implementation directly (bypassing the proxy) |
| **Finding** | Sherlock — Rio Vesting Escrow, 2024-01 · #29688 (H-1) · reporter **IllIllI** |
| **Report** | [2024-01-rio-vesting-escrow-judging](https://github.com/sherlock-audit/2024-01-rio-vesting-escrow-judging/issues/60) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.md) |
| **Status** | Audit finding — acknowledged, fixed in [rio-org/rio-vesting-escrow#6](https://github.com/rio-org/rio-vesting-escrow/pull/6). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC and real code) |

This is an **audit finding**, not a historical on-chain incident. The real
Rio escrow uses a clone-with-immutable-args pattern very close to Solady's
`Clone.sol`; the PoC reproduces the `factory()`/`recipient()`/`vote()` logic
faithfully with a fixed-length calldata-tail scheme standing in for Solady's
dynamic length-suffix encoding (see file header for why).

---

## TL;DR

1. Every Rio escrow "clone" is a thin proxy that DELEGATECALLs a single
   SHARED implementation contract for all of its logic.
2. That implementation reads its own `factory()` and `recipient()`
   "immutable" identity from the tail of `msg.data` — bytes a legitimate
   proxy always appends the same way on every forwarded call.
3. Nothing stops a caller from calling the implementation **directly**
   (bypassing the proxy) with a **hand-forged** calldata tail.
4. An attacker names themselves `recipient()` (bypassing the `onlyRecipient`
   modifier, since `msg.sender` is themselves too) and points `factory()` at
   their own contract, so `_votingAdaptor()` — which asks the factory —
   resolves to attacker code.
5. `vote()`'s delegatecall then executes fully attacker-controlled code
   **with the implementation's own address/storage identity** — including a
   `selfdestruct`. **HARM**: the shared implementation is destroyed;
   every clone that delegates to it is permanently bricked.

---

## The vulnerable code

`VestingEscrow.sol#factory` / `#vote` (verbatim, per the finding):

```solidity
/// @notice The factory that created this VestingEscrow instance.
function factory() public pure returns (IVestingEscrowFactory) {
    return IVestingEscrowFactory(_getArgAddress(0));   // @> immutable arg read from calldata tail
}

/// @notice Participate in a governance vote using all available tokens on the contract's balance.
function vote(bytes calldata params) external onlyRecipient whenVotingAdaptorIsSet returns (bytes memory) {
    return _votingAdaptor().functionDelegateCall(abi.encodeCall(IVotingAdaptor.vote, (params)));
    // @> delegatecall target resolved from the forgeable factory()/recipient() above
}
```

Per the finding's own thread, `recipient()` is read from
`_getArgAddress(40)`, and `_votingAdaptor()` asks the (also forgeable)
`factory()` for its voting adaptor — so forging `factory()` alone redirects
both the authorization check's implicit trust AND the delegatecall target.

The attacker's forged direct call (verbatim from the finding's own `Bomb`
PoC):

```solidity
contract Bomb {
    function attack(address impl) external {
        (bool success, ) = impl.call(abi.encodePacked(
            bytes4(keccak256("vote(bytes)")), bytes32(0),
            address(this), address(this), address(this),   // forged factory/recipient
            uint40(block.timestamp), uint40(block.timestamp + 1), uint40(0), uint40(1), uint16(82)
        ));
        require(success);
    }
    function votingAdaptor() external view returns (address) { return address(this); }
    function vote(bytes calldata) external {
        selfdestruct(payable(address(0)));
    }
}
```

---

## Root cause

The clone-with-immutable-args pattern is unsafe whenever one of the
"immutable" arguments controls an address that gets `delegatecall`'d. The
values are only immutable in the sense that a LEGITIMATE proxy always
appends the same bytes — they are ordinary calldata, fully controlled by
whoever calls the implementation directly.

## Preconditions

- The shared implementation contract is deployed and reachable by direct
  call (true by construction — it must be, for the proxies to delegatecall
  it).
- No guard restricts the implementation's own entry points to
  delegatecall-only execution (the project's fix adds exactly this).

## Attack walkthrough

From [output.txt](output.txt), reproducing the finding's own attack:

1. The shared `VestingEscrowVuln` implementation is deployed — every escrow
   clone in the protocol delegatecalls it for voting/revocation/withdrawal
   logic.
2. The implementation is funded with 1 ETH (a PoC-only step, purely so the
   coming destruction has an immediately observable on-chain effect — see
   note below).
3. `Bomb.attack()` calls `vote()` on the implementation DIRECTLY, with a
   forged calldata tail: `recipient()` = Bomb itself (satisfies
   `onlyRecipient`, since Bomb is also `msg.sender`), `factory()` = Bomb
   itself.
4. `_votingAdaptor()` resolves to Bomb (via the forged `factory()`), so
   `vote()`'s delegatecall executes Bomb's code — **with the
   implementation's own identity** (`address(this) == impl` throughout the
   delegatecall chain).
5. **HARM**: Bomb's delegatecalled code runs `selfdestruct`, targeting the
   implementation. Its ETH balance is forced to zero — proof the opcode
   fired against the implementation's own identity. The SAME call queues
   the implementation's code and storage for deletion (a certain outcome
   once the transaction lands, since it was created in this very
   transaction — EIP-6780's same-tx rule applies). Every clone delegating to
   this now-empty address will trivially "succeed" on every call while
   executing NOTHING — voting, revocation, and withdrawal logic is
   permanently gated behind a silent no-op, freezing every clone's
   already-vested-but-unwithdrawn tokens. Control tests confirm a
   legitimate clone (using its OWN real, non-forged immutable args) votes
   normally, and a bare direct call with no forged args reverts — proving
   the bypass specifically requires the forged calldata tail.

## Diagrams

```mermaid
flowchart TD
    A[Shared VestingEscrow implementation deployed] --> B[Every escrow clone delegatecalls it for ALL logic]
    B --> C[Attacker calls the implementation DIRECTLY with forged calldata]
    C --> D["recipient() forged to attacker -> onlyRecipient passes"]
    C --> E["factory() forged to attacker -> _votingAdaptor() resolves to attacker code"]
    D --> F[vote's delegatecall executes attacker code as the implementation]
    E --> F
    F --> G[Attacker code runs selfdestruct]
    G --> H[Implementation destroyed]
    H --> I[Every clone now delegatecalls an empty account: silent no-op]
    I --> J[Harm: vesting/voting/withdrawal logic bricked, funds frozen]
```

```mermaid
sequenceDiagram
    participant Bomb as Bomb (attacker)
    participant Impl as VestingEscrow implementation
    Bomb->>Impl: vote() with forged calldata tail (recipient=Bomb, factory=Bomb)
    Note over Impl: onlyRecipient: msg.sender(Bomb) == recipient()(Bomb) -> passes
    Impl->>Bomb: factory().votingAdaptor() -> Bomb itself
    Impl->>Bomb: delegatecall vote() [address(this) stays == Impl]
    Bomb->>Bomb: selfdestruct(address(0))
    Note over Impl: implementation's ETH -> 0#59; code+storage queued for deletion
    Note over Impl: EVERY clone delegating here is now bricked
```

## Remediation

Per the project's actual fix
([rio-org/rio-vesting-escrow#6](https://github.com/rio-org/rio-vesting-escrow/pull/6)):
never rely on a forgeable calldata-derived value for anything that gets
delegatecall'd. Add an `onlyDelegateCall`-style guard (mirroring OpenZeppelin's
UUPS pattern) on `vote()`/`voteWithReason()`/`_delegate()`, using a real
`immutable` contract variable set at construction time to detect and reject
direct calls to the implementation.

## Fix

**Allow vote() only through a delegatecall from an escrow clone.** The implementation stores
its own address in an immutable when it is deployed, and `vote()` gets an `onlyDelegateCall`
modifier that reverts when `address(this)` is that address. A clone reaches the code by
delegatecall, so for it `address(this)` is the clone and the check passes; a direct call to the
shared implementation reverts. Nothing else changes: the immutable lives in the code, not in
storage, and the external interface is the same. This is the fix Rio shipped
([rio-org/rio-vesting-escrow#6](https://github.com/rio-org/rio-vesting-escrow/pull/6)).

```diff
+abstract contract OnlyDelegateCall {
+    /// @notice Throws when called directly.
+    error CALL_NOT_DELEGATE_CALL();
+
+    /// @dev The address of the original contract that was deployed.
+    address private immutable _ORIGINAL;
+
+    /// @dev Sets the original contract address.
+    constructor() {
+        _ORIGINAL = address(this);
+    }
+
+    /// @notice Only allows delegate calls.
+    modifier onlyDelegateCall() {
+        if (address(this) == _ORIGINAL) revert CALL_NOT_DELEGATE_CALL();
+        _;
+    }
+}
 ...
-contract VestingEscrowVuln {
+contract VestingEscrowVuln is OnlyDelegateCall { // FIX: inherits the delegatecall-only guard
 ...
-    function vote() external onlyRecipient whenVotingAdaptorIsSet returns (bytes memory result) {
+    function vote() external onlyRecipient onlyDelegateCall whenVotingAdaptorIsSet returns (bytes memory result) {
```

**Why it stops the exploit.** The attack only works when `vote()` runs as the implementation
itself: Bomb calls the shared implementation directly and forges the calldata tail so that
`recipient()` and `factory()` both name Bomb. The forged recipient still passes `onlyRecipient`,
but `onlyDelegateCall` then sees `address(this) == _ORIGINAL` and reverts with
`CALL_NOT_DELEGATE_CALL()` before `_votingAdaptor()` is read, so Bomb's code is never
delegatecalled and no `selfdestruct` runs. `Bomb.attack()` returns `false` and the PoC's
`run()` reverts with `attack call should succeed (selfdestruct does not revert)`. Run outside
that wrapper, the implementation keeps its 1 ETH and its code, and a clone created after the
blocked attack still votes. A forged tail cannot get past the check: `_ORIGINAL` is in the
implementation's bytecode, not in calldata.

**Provenance.** Rio's merged fix (PR #6) adds `src/utils/OnlyDelegateCall.sol` and puts its
modifier on `vote()`, `voteWithReason()` and the internal `_delegate()`, the three paths that
delegatecall the factory-supplied voting adaptor. The mixin is copied verbatim into the PoC
file (without its own `pragma` line). The PoC's reduced `VestingEscrowVuln` only has `vote()`,
so that is the one function that gets the modifier, in the same position as in Rio's code
(after `onlyRecipient`). Sherlock's recommendation was to use a state/contract variable for
anything that is delegatecalled; the reporter reviewed PR #6 on the issue and confirmed it
mitigates the bug.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.sol](patch/src/test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.sol);
[test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_patch.sol](test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_patch.sol)
runs the same `Exploit` and `Bomb` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_selfdestructBricksImplementation` (control, original code) | PASS: the forged direct `vote()` succeeds and the implementation's 1 ETH goes to 0 (selfdestruct ran as the implementation) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attack call should succeed (selfdestruct does not revert)`; the direct call reverts with `CALL_NOT_DELEGATE_CALL()`; the implementation keeps 1 ETH and its code; a new clone still votes |
| `test_patched_cloneVotesThroughDelegateCall` (functionality) | PASS: a clone votes twice through the patched implementation (vote count 2 in the clone's storage); a non-recipient caller is still rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed implementation. "Go to the fix" stops on the `onlyDelegateCall`
check that rejects Bomb's direct call.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: all three tests PASS:
#   test_control_legitimateCloneVotesNormally      (control: honest clone works)
#   test_control_directCallWithoutForgedArgs_reverts (control: bare direct call reverts)
#   test_selfdestructBricksImplementation           (attack: forged direct call destroys the implementation)
```

PoC source: [test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp.sol](test/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations_exp.sol)
— the verbatim vulnerable `factory()`/`recipient()`/`vote()` logic, the
attacker's `Bomb`, a legitimate `VestingEscrowClone` (control), and two
control tests.

> Note on observability: SELFDESTRUCT's code/storage deletion is deferred to
> the END of the transaction by the EVM — it cannot be observed mid-call.
> This is the EXACT limitation the finding's own PoC hit: *"Because of a
> foundry bug the test is not able to show the end result of the
> selfdestruct(), so I've added a print statement."* This PoC instead proves
> the same underlying fact via an immediately observable channel: the
> implementation is force-funded with ETH before the attack, and its balance
> is asserted to hit zero afterward — mechanical proof that SELFDESTRUCT
> fired with the implementation's own identity. Because the implementation
> is created in this same transaction, EIP-6780's same-tx rule means the
> code/storage deletion is a certain, deferred consequence of that same
> opcode call.

---

*Reference: finding **#29688 [H-1]** by **IllIllI** in the [Sherlock Rio Vesting Escrow audit (Jan 2024)](https://github.com/sherlock-audit/2024-01-rio-vesting-escrow-judging/issues/60) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/29688-h-1-vaults-can-be-bricked-by-selfdestructing-implementations.md)*
