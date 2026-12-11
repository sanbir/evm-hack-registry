# Oku OracleLess: `procureTokens` pulls from the order recipient, letting an attacker steal a victim's approved tokens

> **Vulnerability classes:** vuln/access-control/missing-check · vuln/defi/direct-drain · vuln/token/transferfrom-source
>
> **Reproduction:** the test deploys the real, unmodified `OracleLess` and `AutomationMaster` from the audited Oku repo (only the opaque tokens are minimal real ERC20s) and runs the real create → fill path, so an attacker turns a victim's leftover approval into a full token theft.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens.md -->
<!-- date: 2024-11 -->

## Root cause

`OracleLess.createOrder` forwards the caller-supplied `recipient` straight into `procureTokens`, which then pulls tokens **from that recipient**, not from `msg.sender`:

```solidity
function createOrder(..., address recipient, ...) external returns (uint96 orderId) {
    procureTokens(tokenIn, amountIn, recipient, permit, permitPayload); // recipient = pull source
    ...
}

function procureTokens(IERC20 token, uint256 amount, address owner, ...) internal {
    ...
    } else {
        token.safeTransferFrom(owner, address(this), amount); // owner == recipient == victim
    }
}
```

Any address with a residual allowance to the protocol can be named as `recipient` by an attacker, and its tokens are pulled into an attacker-crafted order without consent. The attacker then fills their own order through the arbitrary `target`/`txData` call in `fillOrder` → `execute`, keeping the escrowed `tokenIn` and returning only dust `tokenOut`. The same pattern exists in `Bracket.modifyOrder` and `StopLimit`; `OracleLess.procureTokens` is the location cited by the finding.

The real contract is vendored at [`src/oku/contracts/automatedTrigger/OracleLess.sol`](src/oku/contracts/automatedTrigger/OracleLess.sol) (`procureTokens` at L259-282, `execute` at L227-257).

## Exploit walkthrough (numbers from the test)

Precondition: the victim holds `100e18` of a valuable token and has a leftover `100e18` approval to `OracleLess` (e.g. an over-approval from an earlier intended trade).

1. Attacker calls `createOrder(tokenIn, tokenOut, amountIn = 100e18, minAmountOut = 1, recipient = victim, …)`. `procureTokens` pulls `100e18` **from the victim** into `OracleLess`.
2. Attacker calls `fillOrder(0, orderId, target = attacker, txData = swap())`. `execute` approves the attacker's contract for `100e18` of `tokenIn`, then calls it.
3. The attacker's `swap()` does `transferFrom(OracleLess → attacker, 100e18)` and returns `2` wei of the worthless `tokenOut` — enough to clear the `> minAmountOut` and `over spend` checks.
4. `fillOrder` sends the `2` wei `tokenOut` to the recipient (victim). **Result: attacker gains `100e18` of the victim's valuable token; the victim is left with `2` wei of a worthless token.**

```mermaid
sequenceDiagram
    actor Att as Attacker
    actor Vic as Victim (residual approval)
    participant OL as OracleLess (real)
    Att->>OL: createOrder(amountIn=100e18, recipient=Victim)
    OL->>Vic: safeTransferFrom(Victim, OL, 100e18)
    Note over OL: escrow now holds victim's 100e18
    Att->>OL: fillOrder(target=Attacker, txData=swap)
    OL->>Att: approve + call swap()
    Att->>OL: transferFrom(OL, Attacker, 100e18)
    Att->>OL: transfer 2 wei dust tokenOut
    OL->>Vic: send 2 wei tokenOut
    Note over Att: attacker keeps victim's 100e18
```

## Fix

**Pull the order's tokens from the caller, not from the recipient.** `createOrder()` passes
`msg.sender` to `procureTokens()` instead of the caller-chosen `recipient`. The recipient is still
stored on the order and still receives the output and any refund; only the address the tokens are
pulled from changes. No storage, interface or other function changes. This is the fix Oku shipped
in its audit-fix PR ([gfx-labs/oku-custom-order-types#1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)).

```diff
     ) external override returns (uint96 orderId) {
         //procure tokens
-        procureTokens(tokenIn, amountIn, recipient, permit, permitPayload);
+        procureTokens(tokenIn, amountIn, msg.sender, permit, permitPayload); // FIX: pull from the caller, not the recipient
 
         //construct and store order
         orderId = MASTER.generateOrderId(recipient);
```

**Why it stops the exploit.** The attack needs `createOrder()` to spend the victim's leftover
allowance. With the fix, the attacker's `createOrder(…, recipient = victim, …)` makes OracleLess call
`transferFrom(attacker, OracleLess, 100e18)`. The attacker's contract holds no VAL and never approved
OracleLess, so the token reverts with an arithmetic underflow (`Panic(0x11)`) and the whole `run()` is
rolled back: no order exists, nothing is filled, and the victim keeps its 100 VAL and its 100 VAL
approval. `modifyOrder()` still pulls from `order.recipient`, which is safe because it already
requires `msg.sender == order.recipient`.

**Provenance.** The Sherlock finding (issue #789) recommends funding the order from `msg.sender`;
Oku's PR #1 does exactly that in `OracleLess.createOrder` and also moves `Bracket` and `StopLimit` to
pull from `msg.sender`. The patch takes only the one-line `OracleLess.createOrder` change, the code
this PoC runs; the PR's other changes (order fee, pause, `nonReentrant`, `amountIn != 0`) address
other findings and are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens.sol](patch/src/test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens.sol);
[test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens_patch.sol](test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_steals_victim_tokens_via_recipient_transferFrom` (control, original code) | PASS: attacker ends with the victim's 100e18 VAL; the victim gets 2 wei of the worthless token |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; the victim keeps 100e18 VAL and its 100e18 allowance, the attacker gets 0, no order exists |
| `test_patched_createAndFillOrderStillWorks` (orders still work) | PASS: the creator funds a 50e18 order for another recipient, whose own 70e18 (max-approved) stays untouched; the fill pays the recipient 50e18 tokenOut |
| `test_patched_cancelRefundsRecipient` (cancel still works) | PASS: a 10e18 order is escrowed and refunded in full on cancel |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `OracleLess`. "Go to the fix" stops in `createOrder()` where the tokens
are now pulled from the caller, just before the token call that reverts.

## Reproduce

```bash
# from the evm-hack-registry root
_shared/run-poc/run_poc.sh 44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens_exp -vvvvv
```

Expected: `1 passed`. The test in [`test/44378-…_exp.sol`](test/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens_exp.sol) asserts the attacker contract ends holding the victim's `100e18` while the victim is left with only `2` wei of a worthless token.

## Sources

- [AuditVault finding #44378](https://github.com/Auditware/AuditVault/blob/main/findings/44378-h-8-insecure-calls-to-safetransferfrom-leads-to-users-tokens.md)
- [Sherlock Oku contest (issue #789)](https://github.com/sherlock-audit/2024-11-oku-judging/issues/789)
- Audited source: [`sherlock-audit/2024-11-oku` @ `ee3f781`](https://github.com/sherlock-audit/2024-11-oku/blob/ee3f781a73d65e33fb452c9a44eb1337c5cfdbd6/oku-custom-order-types/contracts/automatedTrigger/OracleLess.sol#L280)
- Fix: [gfx-labs/oku-custom-order-types PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)
