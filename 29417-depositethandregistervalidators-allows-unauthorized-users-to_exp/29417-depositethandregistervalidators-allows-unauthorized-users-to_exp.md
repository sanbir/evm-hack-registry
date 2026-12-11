# P2P — depositEthAndRegisterValidators transfers an uncapped SSV amount

> **Vulnerability classes:** vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29417-depositethandregistervalidators-allows-unauthorized-users-to.md -->
<!-- date: 2023-10 -->

## Key info

| | |
|---|---|
| **Protocol** | P2P.org SSV proxy |
| **Finding** | MixBytes, AuditVault 29417 |
| **Vulnerable code** | `i_ssvToken.transfer(p2pSsvProxy, _ssvPayload.tokenAmount)` |
| **Harm** | The caller moves 1000000 SSV into their proxy. The factory is left at 0. They then take the 32 ETH back. A 1000 cap leaves 999000. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`depositEthAndRegisterValidators` is callable by anyone who posts 32 ETH per validator and names an allowed operator. It does not run the ETH-for-SSV check that `registerValidators` uses. `SsvPayload.tokenAmount` is transferred from the factory to the new proxy with no maximum. The caller sets it to the whole reserve, 1000000 SSV. The proxy's client is the caller. The 32 ETH is a beacon deposit under the caller's own withdrawal credentials, and they claim it back. The factory SSV balance is 0 until the owner recovers it.

## The vulnerable code

`P2pSsvProxyFactory.sol` around the audited transfer. `registerValidators` calls `_checkEthValue(tokenAmount)`. This function does not.

```solidity
function depositEthAndRegisterValidators(...) external payable returns (address p2pSsvProxy) {
    _makeBeaconDeposits(_withdrawalCredentialsAddress);
    p2pSsvProxy = _registerValidators(_ssvPayload);
}

p2pSsvProxy = address(new P2pSsvProxy(msg.sender));
// @> VULN: tokenAmount is chosen by the caller and is not capped.
i_ssvToken.transfer(p2pSsvProxy, _ssvPayload.tokenAmount);
```

`_makeBeaconDeposits` requires `msg.value == 32 ETH` and packs the caller's address into the `0x01` withdrawal credentials.

## Root cause

The SSV reserve is spent on a caller-supplied amount. The operator allow-list checks the operators in the payload, not that the caller is the operator. One 32 ETH deposit is enough to name the whole reserve.

## Preconditions

The factory holds 1000000 SSV. At least one operator id is on the allow-list, and the caller includes that operator. The caller can post 32 ETH. They set withdrawal credentials to themselves.

## Attack walkthrough

1. The factory balance is 1000000 SSV. The caller is not the operator owner.
2. They call `depositEthAndRegisterValidators` with 32 ETH, their own withdrawal address, and `tokenAmount` 1000000.
3. The 32 ETH is deposited with credentials that pack the caller's address.
4. `transfer` sends `tokenAmount` to the new proxy. There is no cap.
5. The proxy's SSV balance is 1000000 and `client()` is the caller.
6. The factory balance is 0. A later registration cannot be funded.
7. The caller claims the beacon deposit. 32 ETH comes back.

Control rejects `tokenAmount` above 1000. The 1000000 payload reverts. A deposit of 1000 SSV leaves 999000 in the factory.

## Diagrams

```mermaid
flowchart TD
    A["Factory holds 1000000 SSV"] --> B["Caller posts 32 ETH with their own withdrawal credentials"]
    B --> C["VULN: transfer sends tokenAmount with no cap"]
    C --> D["Proxy client is the caller and holds 1000000 SSV"]
    D --> E["Factory balance is 0"]
    E --> F["Caller claims the 32 ETH back. A 1000 cap leaves 999000"]
```

## Impact

1000000 SSV leaves the factory and sits in a proxy the caller controls. The factory cannot fund the next client until the owner withdraws it back. The caller does not lose the 32 ETH: the withdrawal credentials are theirs, and the claim returns 32 ETH. With a 1000 SSV maximum, the same payload reverts and a capped registration leaves 999000 in the factory.

## Remediation

Cap `SsvPayload.tokenAmount` on `depositEthAndRegisterValidators` the way a later revision checks a per-validator maximum, or require the same ETH coverage `_checkEthValue` already applies to `registerValidators`.

## Fix

**Cap the SSV tokenAmount per validator in depositEthAndRegisterValidators.** The function now
calls `_checkTokenAmount` before the beacon deposit and reverts when `tokenAmount` exceeds the
maximum SSV per validator times the validators being deposited. Nothing else changes: same storage
layout, same external interface; the transfer line and `depositCapped` are unchanged.
This is the fix P2P shipped ([p2p-ssv-proxy commit 67086f6](https://github.com/p2p-org/p2p-ssv-proxy/commit/67086f60eae25eeb5abfec43920c4b8346a2fe09)).

```diff
     {
+        _checkTokenAmount(_ssvPayload.tokenAmount, msg.value / COLLATERAL); // FIX: cap SSV per deposited validator
         _makeBeaconDeposits(withdrawalCredentialsAddress);
         p2pSsvProxy = _registerValidators(_ssvPayload);
     }
 
+    function _checkTokenAmount(uint256 _tokenAmount, uint256 _validatorCount) private pure {
+        if (_tokenAmount > MAX_SSV * _validatorCount) {
+            revert P2pSsvProxyFactory__TokenAmountTooHigh(_tokenAmount, MAX_SSV * _validatorCount);
+        }
+    }
+
```

**Why it stops the exploit.** The attack is one 32 ETH deposit that asks for `tokenAmount` 1000000,
the whole reserve. 32 ETH is one validator, so the patched factory allows at most 1 x 1000 SSV and
reverts `TokenAmountTooHigh(1000000, 1000)` before the beacon deposit and before any proxy is
created. The revert unwinds `run()`: no SSV leaves the factory (it keeps all 1000000), no deposit is
locked, and the caller keeps the 32 ETH. An honest client asking for up to 1000 SSV per validator
still registers.

**Provenance.** MixBytes recommended limiting the SSV transferred to a reasonable amount; its report
marks the finding fixed in commit 67086f6. That commit adds
`_checkTokenAmount(_ssvPayload.tokenAmount, _ssvPayload.ssvValidators.length)` at the top of
`depositEthAndRegisterValidators`, against an owner-set `s_maxSsvTokenAmountPerValidator` that must
be non-zero. This reduction has no owner (the exploit deploys the factory) and no validator list, so
the patch uses the file's existing `MAX_SSV` constant (1000) as the per-validator maximum and counts
validators from the ETH sent (one per 32 ETH). The commit's setter, getter, new errors and `uint112`
storage repacking are left out; the existing `TokenAmountTooHigh` error is reused.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29417-depositethandregistervalidators-allows-unauthorized-users-to.sol](patch/src/test/29417-depositethandregistervalidators-allows-unauthorized-users-to.sol);
[test/29417-depositethandregistervalidators-allows-unauthorized-users-to_patch.sol](test/29417-depositethandregistervalidators-allows-unauthorized-users-to_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_caller_drains_the_ssv_reserve` (control, original code) | PASS: 1000000 SSV drained to the caller's proxy, factory left 0, 32 ETH returned |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `TokenAmountTooHigh(1000000, 1000)`; factory keeps 1000000 SSV, no proxy, no deposit |
| `test_patched_honestDepositStillRegisters` (functionality) | PASS: 32 ETH + 1000 SSV registers; proxy holds 1000, factory 999000, deposit under the client's credentials |
| `test_patched_capIsPerValidator` (functionality) | PASS: 1001 SSV for one validator reverts `TokenAmountTooHigh(1001, 1000)` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the `TokenAmountTooHigh` revert in
`_checkTokenAmount`.

## How to reproduce

```bash
cd 29417-depositethandregistervalidators-allows-unauthorized-users-to_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/29417-depositethandregistervalidators-allows-unauthorized-users-to.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/P2P.org/SSV%20Integration/README.md
- Audited file: `src/p2pSsvProxyFactory/P2pSsvProxyFactory.sol` at `9dd4728002d9c275e29e8ba38bcf7d90efc7531b`
