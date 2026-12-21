# GlueX V2: partner share consumes the whole surplus and the protocol is paid 0

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 OUT of surplus paid to the partner; protocol treasury receives 0 |
| **Vulnerable contract** | `GluexRouter.swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Partner surplus share plus partner slippage share can zero the protocol share |

## TL;DR

`swap` subtracts the partner's surplus share and the partner's slippage share from the surplus, and `protocolSlippageShare` has no minimum. With a 50% partner surplus share, a 25% partner slippage share, and a 0 protocol slippage share, a 100 OUT surplus is paid entirely to the partner. The treasury transfer is 0.

## The vulnerable code

```solidity
uint256 partnerSurplus = (surplus * partnerSurplusShare) / 10000;
uint256 partnerSlippage = (slippage * partnerSlippageShare) / 10000;
uint256 partnerShare = partnerSurplus + partnerSlippage;
uint256 protocolSurplus = surplus - partnerShare;
uint256 protocolSlippage = (slippage * protocolSlippageShare) / 10000;
protocolShare = protocolSurplus + protocolSlippage;
```

The audited router has the same subtraction. A minimum on `protocolSlippageShare` is what stops a configured partner from taking the whole surplus.

## Root cause

The protocol share is a remainder. Nothing requires that remainder to be positive, and the protocol's own slippage share can be zero.

## Preconditions

- A swap produces 100 OUT of surplus.
- Partner surplus share is 50 and partner slippage share is 25. Protocol slippage share is 0.

## Attack walkthrough

1. The router records a 100 OUT surplus.
2. Partner share is computed as the whole 100.
3. Protocol share is 0.
4. The partner is transferred 100 OUT. The treasury balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Swap surplus is 100 OUT"] --> B["Partner surplus share is 50 percent"]
    B --> C["Partner slippage share takes the rest"]
    C --> D["Protocol slippage share is 0"]
    D --> E["Treasury transfer is 0 and the partner keeps 100 OUT"]
```

## Impact

The protocol earns nothing on a swap that generated a real surplus. This run pays the entire 100 OUT to the partner.

## Fix

**Require a 30% protocol slippage share and pay protocol surplus from partner surplus only.** `settle` now reverts when `protocolSlippageShare` is below 3000 bps, and `protocolSurplus` is `surplus - partnerSurplus` rather than `surplus - partnerShare`. Storage layout and the `settle` interface are unchanged. This is the share floor and surplus remainder GlueX shipped on the verified [GluexRouter](https://etherscan.io/address/0xe95f6eaeae1e4d650576af600b33d9f7e5f9f7fd#code).

```diff
     uint256 public lastSurplus;
+    uint256 public constant _MIN_PROTOCOL_SLIPPAGE_SHARE_LIMIT = 3000; // 30% (3000 bps)
+
+    error ProtocolSlippageShareTooLow();
 
     constructor(OutToken token_, address treasury_, address partner_) {
...
     ) external returns (uint256 protocolShare) {
+        if (protocolSlippageShare < _MIN_PROTOCOL_SLIPPAGE_SHARE_LIMIT) revert ProtocolSlippageShareTooLow();
         lastSurplus = surplus;
         uint256 partnerSurplus = (surplus * partnerSurplusShare) / 10000;
         uint256 partnerSlippage = (slippage * partnerSlippageShare) / 10000;
         uint256 partnerShare = partnerSurplus + partnerSlippage;
-        uint256 protocolSurplus = surplus - partnerShare;
-        uint256 protocolSlippage = (slippage * protocolSlippageShare) / 10000; // @> VULN: protocolSlippageShare has no minimum, so this term is 0
-        // FIX: require(protocolSlippageShare >= MIN_SHARE) before the line above
+        uint256 protocolSurplus = surplus - partnerSurplus;
+        uint256 protocolSlippage = (slippage * protocolSlippageShare) / 10000;
         protocolShare = protocolSurplus + protocolSlippage;
```

**Why it stops the exploit.** The run calls `settle(100 ether, 200 ether, 5000, 2500, 0)`. `protocolSlippageShare` of 0 is below 3000, so `settle` reverts with `ProtocolSlippageShareTooLow` before any transfer. The partner balance stays 0, the treasury stays 0, and the router keeps the 300 OUT minted in the constructor. With a 3000 bps protocol slippage share and the same partner shares, an honest settle pays the partner 100 OUT and the treasury 110 OUT (50 leftover surplus plus 60 slippage).

**Provenance.** Shieldify H-01 recommended `require(desc.protocolSlippageShare >= MIN_SHARE, "protocol share too low")` and recorded the team response as Fixed ([GlueX V2 Security Review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/GlueX-V2-Security-Review.md)). The verified GluexRouter at `0xe95f6eaeae1e4d650576af600b33d9f7e5f9f7fd` uses `_MIN_PROTOCOL_SLIPPAGE_SHARE_LIMIT = 3000`, reverts `ProtocolSlippageShareTooLow`, and computes `protocolSurplus = surplus - partnerSurplus`. This patch applies those two changes to the PoC's `settle`. The live router also bounds partner shares and `protocolSurplusShare`; those checks are not needed to stop this run. The write-up's vulnerable-code note that a minimum on `protocolSlippageShare` is what stops a partner from taking the whole surplus is incomplete: the shipped remainder is `surplus - partnerSurplus`, so partner slippage is no longer subtracted from surplus.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield.sol](patch/src/test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield.sol); [test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield_patch.sol](test/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_treasury_receives_zero` (control, original code) | PASS: treasury 0, partner 100 OUT, `lastProtocolShare` 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ProtocolSlippageShareTooLow`; partner 0, treasury 0, router keeps 300 OUT |
| `test_patched_settlePaysTreasuryAndPartner` (functionality) | PASS: settle with shares 5000 / 2500 / 3000 pays partner 100 OUT and treasury 110 OUT; 2999 bps still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `protocolSlippageShare` check that now reverts.

## How to reproduce

```bash
cd 61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61337-h-01-protocol-can-receive-zero-shares-despite-surplus-shield.md
- Shieldify review: https://github.com/shieldify-security/audits-portfolio-md/blob/main/GlueX-V2-Security-Review.md
