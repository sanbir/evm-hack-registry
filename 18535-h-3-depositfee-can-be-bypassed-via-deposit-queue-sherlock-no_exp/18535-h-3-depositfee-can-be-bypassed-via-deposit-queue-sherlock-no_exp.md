# Y2K Earthquake — `depositFee` can be bypassed via the deposit queue

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-theft
>
> **Reproduction:** the test deploys the REAL audited `Carousel` (`VaultV2` + a standard
> OpenZeppelin `ERC1155`) — no protocol logic is mocked; only the opaque underlying and
> emissions tokens are minimal real ERC-20s. It charges the dynamic deposit fee on the
> real direct-deposit path and shows the real queue path (`deposit(0,…)` +
> `mintDepositInQueue`) mints the same position for **zero** deposit fee.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.md -->

## Root cause

Audited source: `sherlock-audit/2023-03-Y2K` @ `93e3994`, file
[`Earthquake/src/v2/Carousel/Carousel.sol`](https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol),
vendored here at [`src/src/v2/Carousel/Carousel.sol`](src/src/v2/Carousel/Carousel.sol).

The dynamic `depositFee` (linear from `0` at epoch creation up to `depositFee` bps at
epoch start) is charged **only** on the direct path, `_deposit` for a non-zero epoch id:

```solidity
if (depositFee > 0) {
    ...
    uint256 feeAmount = _assets.mulDivDown(fee, 10000);
    assetsToDeposit = _assets - feeAmount;
    _asset().safeTransfer(treasury, feeAmount);   // fee -> treasury
}
```

The queue path does not. A deposit to epoch `0` is only pushed onto `depositQueue`
(no fee), and `mintDepositInQueue` later mints it while deducting **only** the relayer
fee — never the deposit fee:

```solidity
_mintShares(queue[i].receiver, _epochId, queue[i].assets - relayerFee); // no depositFee
...
asset.safeTransfer(msg.sender, _operations * relayerFee); // relayer paid
```

A late depositor therefore routes into the epoch-0 queue and, in the same transaction,
self-relays `mintDepositInQueue` — minting their epoch position while paying zero deposit
fee and recovering the relayer fee they advanced. The treasury loses the fee revenue.

The fix (Y2K [PR #126](https://github.com/Y2K-Finance/Earthquake/pull/126)) adds a minimum
deposit requirement to `enlistInRollover` and reworks the queue economics so queue mints
are no longer fee-free.

## Reproduction (real numbers)

`relayerFee = 1e18`, `depositFee = 250` (2.5%, the constructor maximum), deposit amount
`100e18`.

- **Honest direct depositor** (Foundry test, warped to `epochBegin`): pays the full
  `100e18 × 250/10000 = 2.5e18` fee to the treasury and receives `97.5e18` shares.
- **Attacker via the queue**: `deposit(0, 100e18)` then self-relayed
  `mintDepositInQueue(1, 1)` → mints `100e18 − 1e18 = 99e18` shares, treasury receives
  `0`, and the `1e18` relayer fee is returned to the attacker (self-relay), so the total
  fee paid is **exactly 0**.

Net effect: the fee-dodger out-mints the honest depositor by `1.5e18` shares (and by the
full `2.5e18` fee once the recovered relayer fee is accounted for), and the protocol
collects nothing.

```mermaid
sequenceDiagram
    participant Direct as Honest depositor
    participant Att as Attacker (depositor + relayer)
    participant Vault as Carousel
    participant Treas as Treasury
    Direct->>Vault: deposit(1, 100e18)  [direct]
    Vault->>Treas: depositFee = 2.5e18
    Note over Direct: gets 97.5e18 shares
    Att->>Vault: deposit(0, 100e18)  [queue, no fee]
    Att->>Vault: mintDepositInQueue(1, 1)  [self-relay]
    Note over Vault: mints 99e18 shares<br/>NO depositFee
    Vault->>Att: relayerFee 1e18 returned
    Note over Treas: receives 0 from queue path
    Note over Att: 99e18 shares, net fee = 0
```

## Fix

**Charge the time-based deposit fee when minting queued deposits.** `mintDepositInQueue()` now
takes the same linear `depositFee` a direct deposit pays, for the target epoch at the moment of
the mint, sends it to the treasury and mints `assets - fee - relayerFee`. The fee formula moves
into a new view helper, `getEpochDepositFee()`, with the same arithmetic as `_deposit()`. No
storage, constructor or existing function signature changes. This is the fix Y2K shipped for
this issue ([Earthquake PR #126, commit f6e9e28](https://github.com/Y2K-Finance/Earthquake/pull/126/commits/f6e9e28182b69168a6ac57cdc16acee284210f21)).

```diff
         while ((length - _operations) <= i) {
             // this loop impelements FILO (first in last out) stack to reduce gas cost and improve code readability
             // changing it to FIFO (first in first out) would require more code changes and would be more expensive
+
+            uint256 assetsToDeposit = queue[i].assets;
+
+            if (depositFee > 0) {
+                (uint256 feeAmount, uint256 assetsAfterFee) = getEpochDepositFee(_epochId, assetsToDeposit);
+                assetsToDeposit = assetsAfterFee;
+                _asset().safeTransfer(treasury, feeAmount);
+            }
+
             _mintShares(
                 queue[i].receiver,
                 _epochId,
-                queue[i].assets - relayerFee
+                assetsToDeposit - relayerFee
             );
             emit Deposit(
                 msg.sender,
                 queue[i].receiver,
                 _epochId,
-                queue[i].assets - relayerFee
+                assetsToDeposit - relayerFee
             );
```

```diff
+    function getEpochDepositFee(uint256 _id, uint256 _assets)
+        public
+        view
+        returns (uint256 feeAmount, uint256 _assetsAfterFee)
+    {
+        (uint256 maxX, , uint256 minX) = getEpochConfig(_id);
+        // deposit fee is calcualted linearly between time of epoch creation and epoch starting (deposit window)
+        // this is because late depositors have an informational advantage
+        uint256 fee = _calculateFeePercent(int256(minX), int256(maxX));
+        // min minRequiredDeposit modifier ensures that _assets has high enough value to not devide by 0
+        // 0.5% = multiply by 10000 then divide by 50
+        feeAmount = _assets.mulDivDown(fee, 10000);
+        _assetsAfterFee = _assets - feeAmount;
+    }
```

**Why it stops the exploit.** The dodge works because the queue mint never applies the fee. With
the fix the self-relayed `mintDepositInQueue(1, 1)` at `epochBegin` sends the full `2.5e18` fee
to the treasury and mints `100e18 − 2.5e18 − 1e18 = 96.5e18` shares. The attacker still gets
the `1e18` relayer fee back, so they end with `96.5e18` shares + `1e18` asset = `97.5e18`, exactly
what the honest direct depositor holds. Queue deposits minted early pay little or nothing: at
epoch creation the fee is 0, so relayers who mint promptly keep the queue cheap for honest users.

**Provenance.** The fee block in `mintDepositInQueue()` and the `getEpochDepositFee()` helper are
copied from Y2K's commit f6e9e28 (PR #126, the sponsor's fix for
[Sherlock issue #75](https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/75)). Two other
parts of that commit are left out because they do not fix this bug: `_deposit()` switched to the
same helper (no change in behaviour), and a `minQueueDeposit` setting (new storage, constructor
field and modifier argument) raises the minimum queue deposit against queue spam; the PR's later
commit 9c65916 applies that minimum to `enlistInRollover`. The issue's recommendation, taking a
share of the relayer fee, is not what Y2K shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.sol](patch/src/test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.sol)
([patch/fix.diff](patch/fix.diff));
[test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no_patch.sol](test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no_patch.sol)
runs the PoC's scenario (relayer fee `1e18`, deposit fee 250 bps, `100e18` deposits, warped to
`epochBegin`) against the original and the patched `Carousel`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_queueMintSkipsDepositFee` (control, original code) | PASS: direct deposit pays `2.5e18`, queue path pays `0`; attacker `99e18` shares vs `97.5e18` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: queue mint pays `2.5e18` to the treasury; attacker `96.5e18` shares + `1e18` relayer fee = the direct depositor's `97.5e18` |
| `test_patched_relayerMintAtEpochCreationStillFeeFree` (functionality) | PASS: a queued deposit minted by a relayer at epoch creation pays no fee; user gets `99e18` shares, relayer `1e18` |
| `test_patched_queueMintChargesSameFeeAsDirectDeposit` (functionality) | PASS: mid-window both queued deposits pay `1.25e18` (125 bps), the same as a direct deposit at that moment |
| `test_patched_playgroundRunIsAtZeroFeeInstant` | PASS: the Playground exploit's run happens at epoch creation, where the fee is 0, so it completes unchanged |

The EVM Playground above has no **Patched** mode for this finding: its exploit creates the epoch
and mints from the queue in the same block, when the linear fee is still 0 for every deposit, so a
patched replay would run exactly like the vulnerable one. The fee bypass only shows on a late
mint, which the Foundry test reaches by warping to `epochBegin`.

## Run

```bash
_shared/run-poc/run_poc.sh 18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no_exp -vvvvv
```

Expected: `[PASS] testDepositFeeBypassedViaQueue`. The logs print the direct fee
(`2.5e18`), the queue fee (`0`), and the extra shares gained by fee-dodging (`1.5e18`);
the assertions in
[`test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no_exp.sol`](test/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no_exp.sol)
enforce every number.

## Sources

- [AuditVault finding #18535](https://github.com/Auditware/AuditVault/blob/main/findings/18535-h-3-depositfee-can-be-bypassed-via-deposit-queue-sherlock-no.md)
- [Sherlock 2023-03-Y2K issue #75](https://github.com/sherlock-audit/2023-03-Y2K-judging/issues/75)
- [Audited `Carousel.sol` @ 93e3994](https://github.com/sherlock-audit/2023-03-Y2K/blob/main/Earthquake/src/v2/Carousel/Carousel.sol)
- [Y2K fix PR #126](https://github.com/Y2K-Finance/Earthquake/pull/126)
