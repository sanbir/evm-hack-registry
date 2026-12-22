# Regnum Aurum: anyone can send NFT mint fees to veRAAC instead of the corp

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/defi/fee-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66509-h-08-access-control-missing-on-fee-functions-enables-misuse.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100,000 crvUSD of NFT mint fees paid to veRAAC. RAAC corp receives 0 |
| **Vulnerable contract** | `FeeCollector.claimNFTUnderlying` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Permissionless claim, caller-chosen `feeType` |

## TL;DR

`claimNFTUnderlying` and `claimCollectorRewards` have `nonReentrant` and `whenNotPaused` and no owner check. The caller passes `feeType`. `ROYALTY_FEE` forwards the pulled tokens to veRAAC. `CORP_REVENUE` would forward them to RAAC corp. A caller claims 100,000 crvUSD of NFT mint fees as `ROYALTY_FEE`. veRAAC receives 100,000. The corp receives 0. An owner-only collector ignores the caller's fee type and pays the corp.

## Background

Pashov Audit Group, Regnum Aurum review dated 2025-06-26, finding H-08. The report's example is 100,000 crvUSD of NFT mint fees meant for the RAAC corp revenue pool. Front-running the claim with `ROYALTY_FEE` accounts those fees to veRAAC holders instead.

## The vulnerable code

```solidity
function claimNFTUnderlying(address _token, address target, uint256 amount, bytes32 feeType)
    external
    nonReentrant
    whenNotPaused
    returns (bool)
{
    return _pullAndSplit(_token, target, amount, feeType);
}

// @> VULN: no onlyOwner. The caller-supplied feeType chooses who receives the fees.
if (feeType == ROYALTY_FEE) {
    require(CrvUsd(_token).transfer(veRaac, amount), "ve");
}
```

The owner-only collector drops the caller's fee type and always pays the corp:

```diff
- function claimNFTUnderlying(...) external nonReentrant whenNotPaused returns (bool)
+ function claimNFTUnderlying(...) external returns (bool) {
+     require(msg.sender == owner, "owner");
+     // pay corp, ignore feeType
```

## Root cause

The fee split is an argument. The function that applies it is external. Whitelisting the target does not constrain who may choose the split.

## Preconditions

- The NFT fee source is whitelisted and holds 100,000 crvUSD.
- The source has approved the collector for that amount.
- `ROYALTY_FEE` pays veRAAC. `CORP_REVENUE` pays the corp.

## Attack walkthrough

1. The source is funded with 100,000 crvUSD and approves the collector.
2. The attacker calls `claimNFTUnderlying` with `ROYALTY_FEE` and amount 100,000.
3. The collector pulls 100,000 crvUSD from the source.
4. The royalty branch transfers all of it to veRAAC.
5. The corp balance stays 0 and the source is empty.
6. The control is `onlyOwner`. A stranger's `ROYALTY_FEE` call reverts. The owner claim pays the corp 100,000 even if the passed fee type is `ROYALTY_FEE`.

## Diagrams

```mermaid
flowchart TD
    A["NFT source holds 100000 crvUSD for the corp"] --> B["Anyone calls claimNFTUnderlying with ROYALTY_FEE"]
    B --> C["VULN the collector pulls the 100000 with no owner check"]
    C --> D["veRAAC receives 100000 crvUSD"]
    D --> E["RAAC corp receives 0 and the source is empty"]
    B --> F["Control onlyOwner ignores the caller fee type"]
    F --> G["Owner claim pays the 100000 crvUSD to the corp"]
```

## Impact

veRAAC receives 100,000 crvUSD that the report assigns to the RAAC corp revenue pool. The corp balance is 0. The source cannot be claimed a second time. The owner-only control pays that 100,000 to the corp and rejects the same call from any other address.

## Remediation

Restrict `claimCollectorRewards` and `claimNFTUnderlying` to the fee operator. Do not let the caller select a fee type that changes the beneficiary of funds already collected for a different purpose.

## Fix

**Restrict the fee claims to the fee manager and bind each target's fee type.**
`claimCollectorRewards` and `claimNFTUnderlying` now require the fee manager, and
`_pullAndSplit` rejects a claim whose `feeType` differs from the fee type the fee manager bound
to that target with the new `setTargetFeeType`. The two new state variables are appended after
the last one, the existing layout is unchanged, and the external functions keep their
signatures. This is the behaviour RAAC shipped: in its later core contracts both claim functions
need `FEE_MANAGER_ROLE` and revert with `TargetFeeTypeMismatch` unless the fee type matches the
target's
([FeeCollector.test.js](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/97587ed3688ff62ab67e292719bbd4a33140b264/test/unit/core/collectors/FeeCollector.test.js)).

```diff
     uint256 private locked;
+    address public feeManager;
+    mapping(address => bytes32) public targetFeeType;
 
+    modifier onlyFeeManager() {
+        require(msg.sender == feeManager, "fee manager");
+        _;
+    }
+
     constructor(CrvUsd _token, address _corp, address _ve) {
         token = _token;
         corp = _corp;
         veRaac = _ve;
+        feeManager = msg.sender;
     }
 
+    function setTargetFeeType(address target, bytes32 feeType) external onlyFeeManager {
+        targetFeeType[target] = feeType;
+    }
+
     function claimCollectorRewards(address _token, address target, bytes32 feeType)
         external
+        onlyFeeManager
         nonReentrant
 
     function claimNFTUnderlying(address _token, address target, uint256 amount, bytes32 feeType)
         external
+        onlyFeeManager
         nonReentrant
 
     function _pullAndSplit(address _token, address target, uint256 amount, bytes32 feeType) internal returns (bool) {
         require(whitelisted[target], "target");
+        require(feeType == targetFeeType[target], "fee type");
         require(CrvUsd(_token).transferFrom(target, address(this), amount), "pull");
-        // @> VULN: no onlyOwner. The caller-supplied feeType chooses who receives the fees.
         if (feeType == ROYALTY_FEE) {
```

**Why it stops the exploit.** The attack works by passing `ROYALTY_FEE` for fees that belong to
the corp. With the fix the split is no longer the caller's choice: the claim must use the fee
type the fee manager bound to the NFT fee source, and that source was never bound to
`ROYALTY_FEE`. The claim reverts with `fee type` before anything is pulled, so veRAAC receives 0
and the source keeps all 100,000 crvUSD. Any caller other than the fee manager is rejected
earlier, with `fee manager`.

**Provenance.** Pashov marks H-08 resolved; the fixes-review repository is private and the
FeeCollector source is not in RAAC's public bounty repository, but its tests, docs
(`docs/core/collectors/FeeCollector.md`) and `IFeeCollector` show both checks. The patch
reimplements them in this model: a `feeManager` set to the deployer stands in for
`FEE_MANAGER_ROLE`. Here the `Exploit` contract deploys the collector, so it holds that role and
the replay is stopped by the fee-type binding; the role check is exercised by
`test_patched_strangerCannotClaim`. The recommendation's other half, an owner-only collector that
always pays the corp (the `FeeCollectorFixed` control), would block a stranger but not this
deployer-run attack.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse.sol](patch/src/test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse.sol);
[test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse_patch.sol](test/66509-h-08-access-control-missing-on-fee-functions-enables-misuse_patch.sol)
runs the same `Exploit` against it.

```bash
cd 66509-h-08-access-control-missing-on-fee-functions-enables-misuse_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_royalty_fee_takes_corp_crvusd` (control, original code) | PASS: veRAAC 100,000 crvUSD, corp 0, source 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fee type`; veRAAC 0, corp 0, source keeps 100,000 crvUSD |
| `test_patched_strangerCannotClaim` (access control) | PASS: a stranger's claims (either fee type) and `setTargetFeeType` revert with `fee manager`; source untouched |
| `test_patched_feeManagerClaimPaysCorp` (functionality) | PASS: source bound to `CORP_REVENUE`; a `ROYALTY_FEE` claim reverts, the `CORP_REVENUE` claim pays the corp 100,000 |
| `test_patched_royaltyTargetPaysVe` (functionality) | PASS: a target bound to `ROYALTY_FEE` still pays veRAAC 100,000 via `claimCollectorRewards` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed collector. "Go to the fix" stops on the fee-type check that now
reverts.

## How to reproduce

```bash
cd 66509-h-08-access-control-missing-on-fee-functions-enables-misuse_exp
forge test -vv
```

`test_exploit_royalty_fee_takes_corp_crvusd` asserts veRAAC holds 100,000 crvUSD and the corp holds 0. `test_control_only_owner_pays_corp` asserts a stranger reverts and the owner pays the corp 100,000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66509-h-08-access-control-missing-on-fee-functions-enables-misuse.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
