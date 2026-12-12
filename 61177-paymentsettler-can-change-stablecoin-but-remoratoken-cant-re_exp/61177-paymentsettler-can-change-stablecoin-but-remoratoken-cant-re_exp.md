# Remora: changing PaymentSettler.stablecoin bricks dividend claims

> **Vulnerability classes:** `vuln/logic/incorrect-state-transition` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.md -->
<!-- date: 2025-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC dividends locked in PaymentSettler. claimDividend reverts |
| **Vulnerable contract** | `PaymentSettler.changeStablecoin` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the holder, and the restricted caller in this reduction) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | One stablecoin slot can be updated and the other cannot |

## TL;DR

`RemoraToken.stablecoin` is documented as the same coin `PaymentSettler` uses, and the setter that used to live on `DividendManager` was removed. `PaymentSettler.changeStablecoin` still replaces its own slot. After that call the two addresses differ. `claimDividend` reverts on the mismatch, so 1000 USDC sitting in the settler for the holder is not paid. Before the change, the same claim pays the 1000.

## Background

Cyfrin's 4 July 2025 Remora Pledge v2.0 review, reported by Dacian. `RemoraToken` carries `address public stablecoin` with the comment that it must match the payment settler. `PaymentSettler` has the same member and a `restricted` `changeStablecoin`. Remora fixed this in commit `ced21ba` by deleting `stablecoin` from `RemoraToken` and settling fees through `PaymentSettler.settleTransferFee`. Cyfrin verified that commit.

## The vulnerable code

```solidity
address public stablecoin; // make sure same stablecoin is used here that is used in payment settler
```

```solidity
function changeStablecoin(address newStablecoin) external {
    if (newStablecoin == address(0)) revert InvalidAddress(); // @> VULN: this setter stores newStablecoin and RemoraToken has no matching write
    stablecoin = newStablecoin;
}
```

`claimDividend` reads both slots and reverts when they differ, which is the core payout the report says stops working:

```solidity
address tokenCoin = stablecoin;
address settlerCoin = settler.stablecoin();
if (tokenCoin != settlerCoin) revert("stablecoin mismatch");
```

The report's fix removes the token-side slot entirely:

```diff
- address public stablecoin;
- if (tokenCoin != settlerCoin) revert("stablecoin mismatch");
+ settler.pay(user, amount);
```

## Root cause

The two contracts each store a stablecoin address, and only one of them can change. Any later function that requires the addresses to be equal becomes unreachable. The dividend tokens are already in `PaymentSettler` under the old coin, and `pay` would transfer that old coin. The claim never gets that far.

## Preconditions

- `RemoraToken.stablecoin` and `PaymentSettler.stablecoin` both start as the old USDC.
- The holder is owed 1000, and the settler holds 1000 of the old USDC.
- The restricted caller invokes `changeStablecoin` with a new non-zero coin. `RemoraToken` has no function that can follow it.

## Attack walkthrough

1. Mint 1000 old USDC to the settler and record a 1000 dividend for the holder.
2. Call `changeStablecoin` with a freshly deployed USDC. The settler's slot updates. The token's slot does not.
3. `claimDividend` reads both addresses, sees they differ, and reverts.
4. The settler still holds 1000. The holder's balance is 0.
5. The control calls `claimDividend` before the change. The holder receives 1000 and the settler is empty.

## Diagrams

```mermaid
flowchart TD
    A["Both contracts point at the old USDC and the settler holds 1000"] --> B["changeStablecoin writes a new coin on PaymentSettler only"]
    B --> C["VULN RemoraToken.stablecoin has no setter and stays on the old coin"]
    C --> D["claimDividend compares the two addresses"]
    D --> E["The comparison reverts"]
    E --> F["1000 USDC stays in PaymentSettler and the holder is paid 0"]
```

## Impact

The holder cannot claim 1000 USDC. The coins remain in `PaymentSettler` and every later `claimDividend` reverts on the same mismatch. There is no token function that restores the old pairing. The claim that runs before `changeStablecoin` pays the 1000 in full.

## Remediation

Do not keep a second `stablecoin` on `RemoraToken`. That is the change in `ced21ba`: the token calls `PaymentSettler` for the transfer, so there is only one slot to update. The report also warns that a new coin with different decimals corrupts accounting, which is a separate check on `changeStablecoin` itself.

## Fix

**Remove RemoraToken's own stablecoin and use PaymentSettler's.** `RemoraToken` no longer
stores a stablecoin. Its `stablecoin()` reads `PaymentSettler.stablecoin()`, and
`claimDividend` drops the two-coin comparison and leaves the transfer to `PaymentSettler`.
`PaymentSettler`, `Stablecoin` and the `Exploit` are unchanged. The token's external interface
is unchanged too: `stablecoin()` and the two-argument constructor remain, the coin argument is
simply not stored. Removing the slot changes `RemoraToken`'s storage layout, as Remora's fix did.

```diff
 contract RemoraToken {
-    address public stablecoin; // make sure same stablecoin is used here that is used in payment settler
+    function stablecoin() public view returns (address) { return settler.stablecoin(); } // FIX: no stored copy; PaymentSettler's coin is the only one
     PaymentSettler public settler;
     mapping(address => uint256) public dividendOwed;
 
-    constructor(address _stablecoin, PaymentSettler _settler) {
-        stablecoin = _stablecoin;
+    constructor(address, PaymentSettler _settler) { // FIX: the coin argument is no longer stored
         settler = _settler;
     }
@@
     function claimDividend(address user) external {
-        address tokenCoin = stablecoin;
-        address settlerCoin = settler.stablecoin();
-        if (tokenCoin != settlerCoin) revert("stablecoin mismatch");
         uint256 amount = dividendOwed[user];
         dividendOwed[user] = 0;
         settler.pay(user, amount);
     }
```

**Why it stops the exploit.** The bug needs two stored addresses that can drift apart. With
one address there is nothing to drift: right after `changeStablecoin(new USDC)`,
`RemoraToken.stablecoin()` returns the new USDC. The PoC's `run()` checks that the token is
still stuck on the old coin; that check now fails, so `run()` reverts with `token coin stuck` and
everything is rolled back (no old USDC left in `PaymentSettler`, no dividend booked). Inside the
same run the claim still fails, but for a different and recoverable reason: `pay` now sends the
settler's new coin and the run funded only the old one. The patch test shows the difference. On
the patched code, minting 1000 new USDC to the settler lets the same claim pay the holder 1000.
On the original code, funding the new coin does not help and the claim still reverts with
`stablecoin mismatch`. Moving the old-coin balance after a coin change is an operator step that
neither version models. The report's separate decimals warning about `changeStablecoin` is
outside this patch.

**Provenance.** Cyfrin recommended that both contracts always refer to the same stablecoin,
most simply by removing `stablecoin` from `RemoraToken` and having `PaymentSettler` do the
transfers. Remora did that in commit `ced21ba` and Cyfrin verified it
([report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md)).
The commit's repository is not publicly reachable, so the report's description of the change is
the source. The real fix deletes the token's getter entirely; this patch keeps a one-line
forwarding `stablecoin()` so the token's interface, and the PoC's `Exploit`, still compile.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.sol](patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.sol);
[test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re_patch.sol](test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re_patch.sol)
runs the same `Exploit` against it.

```bash
cd 61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dividend_claim_reverts_and_locks_1000` (control, original code) | PASS: claim reverts, token stays on the old coin, 1000 USDC stays in `PaymentSettler`, holder paid 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `token coin stuck` and is rolled back; after the same steps the token reports the settler's coin, and once the settler holds 1000 new USDC the claim pays the holder 1000 |
| `test_patched_claimPaysInTheSettlersCoin` (functionality) | PASS: a claim pays 1000 in the old coin, then after the switch a claim pays 500 in the new coin; `changeStablecoin(0)` still reverts with `InvalidAddress` |
| `test_vulnerable_fundingTheNewCoinDoesNotHelp` (contrast, original code) | PASS: with 1000 new USDC in the settler, the claim still reverts with `stablecoin mismatch` and the 1000 stays owed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `RemoraToken.stablecoin()`
returning PaymentSettler's new coin, which makes the exploit's `token coin stuck` check fail.

## How to reproduce

```bash
cd 61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re_exp
forge test -vv
```

`test_exploit_dividend_claim_reverts_and_locks_1000` asserts the claim reverts, the two slots differ, and the settler still holds 1000. `test_control_claim_pays_before_the_coin_changes` asserts the claim pays 1000 while the slots still match. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Fix commit: https://github.com/remora-projects/remora-smart-contracts/commit/ced21ba9758b814eb48a09a5e792aa89cc87e8f5
