# Bando — service fees locked in the router

> **Vulnerability classes:** vuln/dos/frozen-funds
>
> That is the only `vuln/` tag on the finding. The finding also tags `impact/loss-of-funds/locked-funds`.

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a 1 ETH service fee paid with a native request stays in `BandoRouterV1`. There is no function that pays it to the owner. |
| **Protocol** | [Bando](https://github.com/bandohq/evm-fulfillment-protocol) router |
| **Vulnerable code** | `BandoRouterV1.requestService` — `deposit{value: request.weiAmount}` after requiring `msg.value == weiAmount + feeAmount` |
| **Bug class** | Fee collected, then not forwarded and not withdrawable |
| **Finding** | Zokyo — Bando, 2024-11-25 · #45849 |
| **Report** | [Zokyo/2024-11-25-Bando.md](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-25-Bando.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.md) |
| **Compiler** | solc 0.8.27, cancun, via_ir |

This is not the missing beneficiary withdraw. That bug is on `BandoFulfillmentManagerV1`. This one is the service-fee balance left inside `BandoRouterV1`.

---

## TL;DR

1. `requestService` requires `msg.value == request.weiAmount + service.feeAmount`.
2. It then calls `escrow.deposit` with value `request.weiAmount` only.
3. The fee (here 1 ETH, on a 2 ETH principal) remains in the router.
4. The audited router has no fee withdraw. Calling `withdrawServiceFees` reverts.
5. The control adds that withdraw. The owner receives the 1 ETH fee. The escrow still holds the 2 ETH principal.

---

## The vulnerable code

The report quotes both pieces. At `bandohq/evm-fulfillment-protocol@a1e3aa2abb472d618bf479a76acf9855f760b145` the sum check lives in `FulfillmentRequestLib.validateRequest` and the deposit lives in `BandoRouterV1.requestService`. Both run on every native request. The reduction inlines the check into `requestService` so the executed lines are the ones the report shows.

```solidity
(bool success, uint256 total_amount) = request.weiAmount.tryAdd(service.feeAmount);
if (!success) {
    revert OverflowError();
}
if (msg.value != total_amount) {
    revert AmountMismatch();
}
// @> VULN: only weiAmount is forwarded, so service.feeAmount is locked here with no withdraw
BandoFulfillableV1(_escrow).deposit{value: request.weiAmount}(serviceID, request);
// FIX: add withdrawServiceFees() that pays address(this).balance to the owner
```

## Root cause

The router is willing to accept the fee (the `msg.value` check fails unless the fee is included) but the only outbound value is `request.weiAmount`. Nothing else in `BandoRouterV1` sends the residual balance to the owner, the beneficiary, or the escrow.

## Preconditions

- A service whose `feeAmount` is non-zero. The PoC uses 1 ETH.
- A caller who pays `weiAmount + feeAmount` in the same transaction. The PoC uses 2 ETH + 1 ETH.
- The deployed router is the pre-fix `BandoRouterV1`, which has `requestService` and does not have a fee withdraw.

## Attack walkthrough

1. Set the service fee to 1 ETH.
2. Call `requestService` with `msg.value` of 3 ETH and `weiAmount` of 2 ETH. The sum check passes.
3. `deposit{value: 2 ETH}` funds the escrow with the principal only.
4. The router balance is 1 ETH. `withdrawServiceFees()` does not exist, so the call reverts.
5. The 1 ETH fee is still in the router.

## Diagrams

```mermaid
flowchart TD
    A["Payer sends 3 ETH: 2 ETH principal plus 1 ETH fee"] --> B["requestService checks msg.value equals weiAmount plus fee"]
    B --> C["deposit is called with value weiAmount only"]
    C --> D["Escrow keeps 2 ETH"]
    D --> E["1 ETH fee remains in BandoRouterV1"]
    E --> F["withdrawServiceFees does not exist and the call reverts"]
    F --> G["1 ETH stays stuck. The owner is paid nothing"]
```

## Impact

Every native `requestService` with a non-zero fee strands that fee in the router. In this run the stranded amount is 1 ETH. The principal is not lost: the escrow holds the 2 ETH. The owner cannot recover the fee until a withdraw is added. The control calls that withdraw and the owner receives exactly 1 ETH.

## PoC

```bash
cd 45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing_exp
forge test -vv
```

`test_exploit_service_fee_stuck_in_router` asserts the router holds 1 ETH, the escrow holds 2 ETH, and the withdraw selector reverts. `test_control_added_withdraw_pays_owner_the_fee` uses the same `requestService` and then `withdrawServiceFees`. The owner wallet's balance increases by 1 ETH and the router ends at 0.

## Remediation

Add a withdraw that pays the accumulated service-fee balance to the owner. Do not change the deposit amount in order to "fix" this: the report's recommendation is the missing withdraw.

```diff
+ function withdrawServiceFees() external {
+     require(msg.sender == owner, "only owner");
+     uint256 amount = address(this).balance;
+     (bool ok,) = owner.call{value: amount}("");
+     require(ok, "fee transfer failed");
+ }
```

## Fix

**Forward the service fee to the escrow and book it there for withdrawal.** `requestService`
deposits the whole `msg.value` (principal plus fee) instead of `request.weiAmount`. The escrow
books the extra as `_accumulatedFees[serviceID]`, and a manager-only `withdrawAccumulatedFees`
pays it out. The router's state, its interface and its payment check are unchanged; the escrow
gains two state variables after `received` and one function. This is the approach Bando shipped
in [commit e6dbaf7](https://github.com/bandohq/evm-fulfillment-protocol/commit/e6dbaf773448ee89f3fda410c2fdf5ab533fd913)
("calculate and withdraw fees").

```diff
 contract BandoFulfillableV1 {
     uint256 public received;
+    address public _manager = msg.sender;
+    mapping(uint256 => uint256) public _accumulatedFees;
 
     function deposit(uint256 serviceID, FulFillmentRequest calldata request) external payable {
         require(serviceID != 0, "Service ID is invalid");
-        require(msg.value == request.weiAmount, "escrow funded with weiAmount");
+        require(msg.value >= request.weiAmount, "escrow funded with weiAmount");
         received += msg.value;
+        _accumulatedFees[serviceID] += msg.value - request.weiAmount; // FIX: the service fee is booked
     }
+
+    function withdrawAccumulatedFees(uint256 serviceID, address payable beneficiary) external {
+        require(_manager == msg.sender, "Caller is not the manager");
+        uint256 amount = _accumulatedFees[serviceID];
+        require(amount > 0, "No fees to withdraw");
+        _accumulatedFees[serviceID] = 0;
+        (bool ok,) = beneficiary.call{value: amount}("");
+        require(ok, "fee transfer failed");
+    }
 }
```

```diff
     function requestService(uint256 serviceID, FulFillmentRequest memory request) public payable returns (bool) {
         ...
         if (msg.value != total_amount) {
             revert AmountMismatch();
         }
-        // @> VULN: only weiAmount is forwarded, so service.feeAmount is locked here with no withdraw
-        BandoFulfillableV1(_escrow).deposit{value: request.weiAmount}(serviceID, request);
-        // FIX: add withdrawServiceFees() that pays address(this).balance to the owner
+        // FIX: the whole payment (weiAmount + feeAmount) goes to the escrow, which books the fee
+        BandoFulfillableV1(_escrow).deposit{value: msg.value}(serviceID, request);
+        // FIX: nothing stays in the router; the fee is withdrawn from the escrow
         return true;
     }
```

**Why it stops the exploit.** The harm is the 1 ETH fee left in `BandoRouterV1` with no way out.
With the fix the router forwards all 3 ETH, so its balance after `requestService` is 0, and the
escrow books the 1 ETH as a withdrawable fee. The PoC's check that the escrow holds only the
2 ETH principal (`require(escrowGot == WEI_AMOUNT)`) therefore fails: `run()` reverts with
`escrow should hold only the principal`. Repeating the same request outside the exploit, the
router ends at 0, the escrow holds 3 ETH with 1 ETH booked, and `withdrawAccumulatedFees` pays
the beneficiary exactly 1 ETH while the 2 ETH principal stays in escrow.

**Provenance.** Zokyo recommended adding a function that withdraws the fees left in the router.
Bando marked the finding Resolved and did something else: commit e6dbaf7 changed
`requestService` to `deposit{value: msg.value}(serviceID, request, feeAmount)` and gave
`BandoFulfillableV1` an `_accumulatedFees` ledger plus `withdrawAccumulatedFees`, which the
manager calls to pay the service's beneficiary. So the Remediation section above is not what
shipped: the deployed fix does change the deposit amount. The patch takes only that part of the
commit, not its new basis-point fee model. Three deviations come from the reduction: the escrow
keeps its two-argument `deposit` (the file's `BandoRouterFixed` control still calls it) and books
`msg.value - weiAmount`, which equals `feeAmount` because the router still requires
`msg.value == weiAmount + feeAmount`; it has no service registry, so the manager (the escrow's
deployer) passes the beneficiary; and the fee is booked at deposit because the reduction has no
fulfillment step (the real escrow books it when a fulfillment succeeds). Zokyo's literal
recommendation would not change this run: the router's owner is the `Exploit`, which cannot
receive ETH, so an owner withdraw would revert and the fee would stay stuck.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.sol](patch/src/test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.sol);
[test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing_patch.sol](test/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_service_fee_stuck_in_router` (control, original code) | PASS: router holds the 1 ETH fee, escrow 2 ETH, no fee withdraw |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `escrow should hold only the principal`; the same request leaves 0 in the router, 1 ETH booked and paid to the beneficiary, 2 ETH principal escrowed |
| `test_patched_feesAccrueAndOnlyManagerWithdraws` (functionality) | PASS: zero-fee request deposits 2 ETH and books nothing; underpayment still reverts `AmountMismatch`; two paid requests book 2 ETH of fees; a non-manager withdraw reverts; the manager pays out 2 ETH and 6 ETH of principal stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router and escrow. "Go to the fix" stops on the deposit that now
forwards the whole payment.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45849-fund-locked-due-to-lack-of-an-implementation-for-withdrawing.md
- Zokyo report (2024-11-25): https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-25-Bando.md
- Fee check: https://github.com/bandohq/evm-fulfillment-protocol/blob/a1e3aa2abb472d618bf479a76acf9855f760b145/contracts/libraries/FulfillmentRequestLib.sol
- Deposit of weiAmount only: https://github.com/bandohq/evm-fulfillment-protocol/blob/a1e3aa2abb472d618bf479a76acf9855f760b145/contracts/BandoRouterV1.sol
