# Catalyst: `checkIfBeneficiaryIsATrustedSafe` validates only the Safe proxy codehash

> **Vulnerability classes:** vuln/theft · vuln/access-control · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `checkIfBeneficiaryIsATrustedSafe` trust gate is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review-april.md -->

## Root cause

`IPSeedTrust.checkIfBeneficiaryIsATrustedSafe` gates every collateral/fee withdrawal (`claimCollateral`, `projectSucceeded`) on the beneficiary being a genuine 2/2 Gnosis Safe co-owned by the `protocolTrustee`. But it only compares the beneficiary **proxy's** codehash to `SAFE_PROXY_130_CODEHASH` and then trusts the `getThreshold()`/`getOwners()`/`isOwner()` values that same proxy returns — it never validates the singleton the proxy delegatecalls to. The vulnerable check, reproduced verbatim from the audited source:

```solidity
  function checkIfBeneficiaryIsATrustedSafe(address beneficiary) public view {
    if (protocolTrustee == address(0)) {
      return; //when no trustee is configured, we're not checking for Safe accounts
    }
    IOwnerManager ownerManager = IOwnerManager(beneficiary);

    if (
@>    beneficiary.codehash != SAFE_PROXY_130_CODEHASH || ownerManager.getThreshold() != 2 // @audit check codehash = SAFE_PROXY_130_CODEHASH not ensure the Gnosis Safe is trusted.
        || ownerManager.getOwners().length != 2 || !ownerManager.isOwner(protocolTrustee)
    ) {
      revert BeneficiaryIsNotTrustful();
    }
  }
```

A Gnosis Safe proxy holds no logic of its own: its singleton address lives in proxy storage slot 0 and every call is delegatecalled to that singleton. Two v1.3.0 proxies pointing at *different* singletons therefore have **identical runtime code and identical codehash**. Checking only the proxy codehash cannot distinguish an honest Safe from one wired to a malicious singleton.

## Why it's exploitable here

Following the finding's `MaliciousGnosisSafe` construction:

1. The attacker deploys a genuine canonical v1.3.0 `GnosisSafeProxy` — so its codehash equals `SAFE_PROXY_130_CODEHASH` exactly — but points it at a **malicious singleton** they control.
2. The malicious singleton lies on the reads the gate depends on: `getThreshold()` returns `2`, `getOwners()` returns `[protocolTrustee, attacker]`, and `isOwner(protocolTrustee)` returns `true`. Every branch of the `if` is satisfied, so `checkIfBeneficiaryIsATrustedSafe` passes — even though the `protocolTrustee` has no real control.
3. The protocol has escrowed `COLLATERAL = 100e18` behind that beneficiary. The attacker calls `claimCollateral()`; the flawed gate passes and the full `100e18` is released to the attacker's Safe.
4. The attacker, as sole real controller, sweeps the drained collateral to itself. `trusteeApprovals` stays `0` — the 2/2 trust requirement was bypassed entirely and `profit == 100e18`.

## Attack path

```mermaid
flowchart TD
  S0["Trust gate guards every withdrawal"]
  S1["Only the proxy codehash is checked"]
  S2["Revert meant to block impostors"]
  S3["claimCollateral leans on the gate"]
  S4["Attacker builds a look-alike Safe"]
  H["Full 100e18 escrow drained — trustee never signed"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `IPSeedTrus…`:

1. **L212** — Trust gate guards every withdrawal: This trust check gates every collateral and fee withdrawal, meant to confirm the beneficiary is a real 2/2 Safe co-owned by the protocol trustee.
2. **L219** — Only the proxy codehash is checked: Root cause: it compares only the Safe proxy's codehash and trusts the owners/threshold the proxy reports, never validating the singleton behind it.
3. **L222** — Revert meant to block impostors: This revert should reject any untrusted beneficiary, but the malicious Safe reports every expected field, so the guard is skipped and execution proceeds.
4. **L230** — claimCollateral leans on the gate: The withdrawal path runs the same flawed trust check before releasing escrow, so passing it hands the project's collateral to the attacker's Safe.
5. **L239** — Attacker builds a look-alike Safe: Setup: the driver deploys a genuine v1.3.0 proxy over a malicious singleton, identical codehash to an honest Safe, clearing the check with no trustee approval.
6. **L242** — Exploit driver wires the pieces: Setup: the Exploit contract assembles the token, an honest reference Safe, the vulnerable IPSeedTrust, and the attacker-controlled malicious Safe.
7. **L250** — High-trust trustee that never signs: Setup: PROTOCOL_TRUSTEE is the high-trust wallet the 2/2 gate is supposed to require, yet it signs and approves nothing throughout the attack.
8. **L252** — Full project escrow at stake: Setup: COLLATERAL is the 100e18 of escrowed collateral and fees the attacker drains once the bypassed trust check lets the withdrawal through.

## Fix

**Require the beneficiary Safe proxy to run the canonical Safe singleton.** `checkIfBeneficiaryIsATrustedSafe()`
now also asks the beneficiary proxy for its singleton with `masterCopy()` and requires it to equal
`SAFE_SINGLETON_130`, the canonical Safe v1.3.0 singleton the contract is configured with. The new
value is an immutable set in the constructor next to `SAFE_PROXY_130_CODEHASH`; storage layout and
the external functions are otherwise unchanged. The `Exploit`, which plays the protocol deployer in
this reproduction, passes the honest singleton to the constructor; its attack is unchanged.

```diff
-    bytes32 public immutable SAFE_PROXY_130_CODEHASH;
+    bytes32 public immutable SAFE_PROXY_130_CODEHASH; address public immutable SAFE_SINGLETON_130; // FIX: the canonical Safe v1.3.0 singleton
 
-    constructor(MiniToken token_, address protocolTrustee_, bytes32 safeProxy130Codehash_) {
+    constructor(MiniToken token_, address protocolTrustee_, bytes32 safeProxy130Codehash_, address safeSingleton130_) {
         token = token_;
         protocolTrustee = protocolTrustee_;
-        SAFE_PROXY_130_CODEHASH = safeProxy130Codehash_;
+        SAFE_PROXY_130_CODEHASH = safeProxy130Codehash_; SAFE_SINGLETON_130 = safeSingleton130_; // FIX
     }
 ...
         if (
-            beneficiary.codehash != SAFE_PROXY_130_CODEHASH || ownerManager.getThreshold() != 2 // @> VULN: only compares the Safe PROXY codehash — never validates the singleton behind it — so a genuine proxy pointing at a malicious singleton passes
-                || ownerManager.getOwners().length != 2 || !ownerManager.isOwner(protocolTrustee)
+            beneficiary.codehash != SAFE_PROXY_130_CODEHASH || ISafeProxy130(beneficiary).masterCopy() != SAFE_SINGLETON_130 // FIX: the verified proxy code itself (no delegatecall) reports its singleton; only the canonical one is trusted
+                || ownerManager.getThreshold() != 2 || ownerManager.getOwners().length != 2 || !ownerManager.isOwner(protocolTrustee)
         ) {
             revert BeneficiaryIsNotTrustful();
         }
 ...
-        vuln = new IPSeedTrust(token, PROTOCOL_TRUSTEE, address(refProxy).codehash); // child nonce 4 (VULN)
+        vuln = new IPSeedTrust(token, PROTOCOL_TRUSTEE, address(refProxy).codehash, address(legitSingleton)); // child nonce 4 (VULN)
 ...
+interface ISafeProxy130 {
+    function masterCopy() external view returns (address);
+}
```

**Why it stops the exploit.** The attack relies on the beneficiary being a genuine v1.3.0 proxy
(so its codehash matches) wired to a malicious singleton that answers `getThreshold()`,
`getOwners()` and `isOwner()` with the values the gate wants. The v1.3.0 proxy answers
`masterCopy()` (`0xa619486e`) from its own code, reading storage slot 0, without delegatecalling the
singleton, and the codehash comparison that runs first guarantees the beneficiary is running exactly
that proxy code. So the singleton cannot lie about itself: the attacker's proxy reports
`MaliciousSafeSingleton`, not `SAFE_SINGLETON_130`, and the check reverts with
`BeneficiaryIsNotTrustful` before the faked owner data is ever read. `run()` reverts,
`claimCollateral()` never pays out, the escrow keeps all 100e18 cCOL and the attacker receives 0.
An honest 2/2 Safe over the canonical singleton still passes.

**Provenance.** Pashov Audit Group's recommendation for C-01 is to validate the singleton behind the
proxy against the canonical Safe v1.3.0 singleton (and to warn users off-chain if it is not in an
allowed list). The report lists a fixes-review commit (`57e66c9`) in
`moleculeprotocol/desci-ecosystem`, but that repository is not public, so the code Catalyst shipped
could not be checked; this patch follows the recommendation. One deviation: the recommendation's
sample reads slot 0 with the Safe's `getStorageAt(0, 1)`, which the proxy delegatecalls to the
singleton, so a malicious singleton could simply return the canonical address. The patch reads the
singleton with `masterCopy()`, which the codehash-verified proxy code answers itself. The sample
hardcodes the mainnet singleton address; this reproduction deploys its own honest singleton, so the
address is a constructor argument, the same way the reproduction already passes
`SAFE_PROXY_130_CODEHASH`. In a deployment that accepts both v1.3.0 singletons (`GnosisSafe` and
`GnosisSafeL2`), both addresses would need to be allowed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf.sol](patch/src/test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf.sol);
[test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_patch.sol](test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own test,
[test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_exp.sol](test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_exp.sol).

```bash
cd 36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_maliciousSingletonBypassesTrust_drainsCollateral` (control, original code) | PASS: both proxies have codehash `0x821e…f5db`; 100e18 cCOL drained with 0 trustee approvals |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BeneficiaryIsNotTrustful`; the escrow keeps 100e18 cCOL, the attacker and its Safe get 0 |
| `test_patched_honestSafeClaimsCollateral` (functionality) | PASS: an honest 2/2 Safe over the canonical singleton passes the check and `claimCollateral()` pays it 100e18 |
| `test_patched_otherBeneficiariesStillRejected` (functionality) | PASS: a canonical Safe without the trustee, a non-proxy contract and an EOA are rejected; with no trustee configured the check is skipped as before |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `IPSeedTrust`. "Go to the fix" stops on the singleton comparison for
the attacker's Safe, just before the revert.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a genuine v1.3.0 proxy over a malicious singleton clears the codehash-only trust gate, then `claimCollateral` drains the full 100e18 project escrow with zero `protocolTrustee` approvals**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
