# UnprotectedArbBot: ungated forwarder drains a pre-granted allowance

<!-- source-defihacklabs: https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209 (UnprotectedArbBot_exp.sol) -->
<!-- defihacklabs-sol: https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/UnprotectedArbBot_exp.sol -->

> **Vulnerability classes:** vuln/logic · vuln/access-control

> **Reproduction:** a self-contained, faithful reconstruction of the incident's core
> bug — local deploy, **no fork** — both gates green (registry `forge test` PASS +
> browser Playground `VERDICT: PASS`). Basis: [DeFiHackLabs PR #1209](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209)
> ([`UnprotectedArbBot_exp.sol`](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/UnprotectedArbBot_exp.sol), the upstream fork replay).

---

## Key info

| | |
|---|---|
| **Loss** | ~16.623 WETH (~$31.7K) |
| **Chain** | Base |
| **Vulnerable contract** | `0xce01759b…` (Finding #2026: ArbBot) |
| **Bug class** | Finding #2026: ArbBot |

---

## Root cause

The bot's execute() forwards an attacker-supplied target+calldata via a low-level CALL with NO access-control check, then sweeps the named token's balance to msg.sender. A different entrypoint IS onlyOwner-gated, so the omission on execute() is the bug. The attacker makes the bot call WETH.transferFrom(owner, bot, 16.623 WETH) against an allowance the owner had pre-granted the bot, then the same call sweeps that WETH to the attacker - 16.623 WETH (~$31.7K) drained from the owner EOA.

```solidity
    // @> VULN: no access control. Anyone can make the bot run an arbitrary call
```

## Why it's exploitable here

The bot's execute() forwards an attacker-supplied target+calldata via a low-level CALL with NO access-control check, then sweeps the named token's balance to msg.sender. A different entrypoint IS onlyOwner-gated, so the omission on execute() is the bug. The attacker makes the bot call WETH.transferFrom(owner, bot, 16.623 WETH) against an allowance the owner had pre-granted the bot, then the same call sweeps that WETH to the attacker - 16.623 WETH (~$31.7K) drained from the owner EOA.

## Attack path

```mermaid
flowchart TD
  S0["The ungated forwarder"]
  S1["Arbitrary call, no caller check"]
  S2["Setup: WETH is the drained asset"]
  S3["Setup: the vulnerable arb bot"]
  S4["Setup: profit accounting"]
  H["The bot's execute() forwards an attacker-supplied target"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **L73** — The ungated forwarder: execute() is public with no caller check - unlike the contract's onlyOwner-gated sweep.
2. **L75** — Arbitrary call, no caller check: Root cause: the attacker-supplied call WETH.transferFrom(owner, bot, 16.623 WETH) runs on a pre-granted allowance, then the same call sweeps the WETH to the attacker.
3. **L88** — Setup: WETH is the drained asset: Setup: WETH is the token the owner pre-approved to the bot and that the attacker walks away with.
4. **L90** — Setup: the vulnerable arb bot: Setup: the arbitrary-call forwarder bot - its execute() entrypoint has no access control.
5. **L93** — Setup: profit accounting: Setup: the exploit tracks the WETH it sweeps out of the owner.
6. **L95** — Setup: wire the scenario: Setup: deploy WETH, the owner wallet, and the bot for the reproduction.
7. **L96** — Setup: deploy WETH: Setup: WETH is minted to the owner, who has a standing allowance to the bot.

## Fix

**Let only the bot's operator call the arbitrary-call forwarder.** `execute()` now starts with
`require(msg.sender == OPERATOR, "not operator")`, the same kind of caller check
`privilegedSweep()` already has. `OPERATOR` is a constant, so it takes no storage slot. The
constructor, the storage layout and the external interface are unchanged, and the file keeps its
119 lines.

```diff
 contract ArbBot {
     address public owner;
     constructor() { owner = msg.sender; }
-
+    address internal constant OPERATOR = 0x0000000000000000000000000000000000000b07; // FIX: the bot's operator, not its deployer
     // A DIFFERENT entrypoint IS gated — proving the omission on execute() is the bug,
     // not an intentionally-open design.
@@
-    // @> VULN: no access control. Anyone can make the bot run an arbitrary call
-    // (here WETH.transferFrom(owner, bot, amt) against a PRE-GRANTED allowance),
-    // then the same call sweeps the token balance to msg.sender.
+    // FIX: execute() makes the bot run an arbitrary call and pays out its balance, so,
+    // like privilegedSweep(), it is closed to everyone but the bot's operator.
     function execute(address target, bytes calldata data, address token) external {
-        (bool ok, ) = target.call(data); // @> VULN: attacker-supplied target+calldata executed with no caller check
+        require(msg.sender == OPERATOR, "not operator"); // FIX: no arbitrary call for strangers
+        (bool ok, ) = target.call(data);
         require(ok, "forwarded call failed");
         IERC20(token).transfer(msg.sender, IERC20(token).balanceOf(address(this)));
     }
```

**Why it stops the exploit.** The attack needs the bot to run
`WETH.transferFrom(owner, bot, 16.623 WETH)` on the allowance the owner granted the bot, and then
to pay the pulled WETH to the caller. On the original code any caller can ask for that, and the
attacker ends with 16.623029776956898128 WETH. On the patched code the caller is the attacker's
`Exploit`, not `OPERATOR`, so `execute()` reverts with `not operator` before the forwarded call
runs. The revert unwinds `run()`: the allowance is not spent, the owner keeps all
16.623029776956898128 WETH, and the attacker and the bot hold 0.

**Provenance.** Derived. The victim bot (`0xa31722ca2a32695280d0e7e325b3dd6d699fc170` on Base) is
unverified, and we found no post-mortem, fix commit or redeployed bot. The DeFiHackLabs PR that
added the incident, [#1198](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1198) (tx
`0xe831f399…27ad7`), names the cause: selector `0x42be3129` runs a caller-supplied call and pays
the output to `msg.sender` with no access control, while a sibling selector is owner-gated. (The
"PR #1209" cited at the top of this write-up is a different incident, FoxLpBondsPool; #1198 is
the PR for this one.) The fix is ours: put a caller check on the forwarder. The obvious form,
`require(msg.sender == owner)` as in `privilegedSweep()`, does not hold in this reproduction,
because the attacker's `Exploit` deploys `ArbBot` and so is its `owner`. The patch therefore pins
the operator as a constant (`OPERATOR`, a placeholder for the account that runs the bot). In the
real bot this would be its owner check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/2026-07-UnprotectedArbBot.sol](patch/src/test/2026-07-UnprotectedArbBot.sol);
[test/2026-07-UnprotectedArbBot_patch.sol](test/2026-07-UnprotectedArbBot_patch.sol) runs the
same `Exploit` against it.

```bash
cd 2026-07-UnprotectedArbBot_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_ungatedForwarder_drainsPreGrantedAllowance` (control, original code) | PASS: 16.623029776956898128 WETH drained from the owner to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not operator`; the owner keeps 16.623029776956898128 WETH, the attacker and the bot hold 0 |
| `test_patched_strangerCannotForward` (direct call by a stranger) | PASS: reverts with `not operator`; the operator's 5 WETH stay put |
| `test_patched_operatorCanStillExecute` (bot still works) | PASS: the operator has the bot pull 2 WETH and sweep it back (operator ends with its 5 WETH, bot empty); a failing forwarded call still reverts with `forwarded call failed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bot. "Go to the fix" stops on the caller check in `execute()` that
now reverts.

## PoC

Registry (Foundry, local deploy — faithful reconstruction + harm-asserting test):

```bash
cd 2026-07-UnprotectedArbBot_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the
harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc`
**VERDICT: PASS**).

## Sources

- **Basis / upstream PoC:** [DeFiHackLabs PR #1209 — UnprotectedArbBot_exp.sol](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/UnprotectedArbBot_exp.sol) (fork replay of the on-chain tx).
- DeFiHackLabs incident collection: [SunWeb3Sec/DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs).
