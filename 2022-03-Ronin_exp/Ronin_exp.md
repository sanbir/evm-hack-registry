# Ronin Bridge Exploit — Sky Mavis Validator Key Compromise (Forged Withdrawals)

> **Vulnerability classes:** vuln/access-control/secret-exposure · vuln/bridge/missing-validation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | ~$625M (173,600 WETH + 25.5M USDC) — the largest DeFi hack at the time |
| **Vulnerable contract** | Ronin Bridge (Ethereum side) — `0x1A2a1c938CE3eC39b6D47113c7955bAa9DD454F2` |
| **Attacker (pranked)** | `0x098B716B8Aaf21512996dC57EB0615e2383E2f96` (Lazarus-group-attributed) |
| **Attack txs** | two `withdrawERC20For` requests (`withdrawalId` 2,000,000 WETH and 2,000,001 USDC) |
| **Chain / block / date** | Ethereum mainnet / 14,442,834 / Mar 23, 2022 |
| **Bug class** | Operational/key-management — the attacker compromised enough Sky Mavis validator nodes to forge a quorum of valid signatures on fake withdrawal requests; the bridge contract's `withdrawERC20For` then honoured them. |

---

## TL;DR

The Ronin bridge's `withdrawERC20For(withdrawalId, user, token, amount, signatures)` releases locked
assets on Ethereum once a **quorum of validator signatures** over the request is verified. The on-chain
contract worked as designed — the defect was *off-chain*: Sky Mavis ran 9 validators but required only
5-of-9 to authorise a withdrawal, and the attacker (attributed to the DPRK Lazarus Group) quietly
compromised **5 validator signing keys** (via a fake job-offer PDF / leaked Axie DAO node signing
service). With 5 valid signatures, they self-issued two enormous withdrawals:

- `withdrawalId 2_000_000`: 173,600 WETH to the attacker.
- `withdrawalId 2_000_001`: 25,500,000,000,000 USDC (= 25.5M USDC) to the attacker.

The PoC **replays these exact forged requests** (pranked as the attacker) against the forked mainnet
bridge at block 14,442,834. Because the signatures in the PoC are the genuine compromised-key
signatures, the bridge's signature quorum check passes and the funds are released. This is a
reproduction of the on-chain *effect* of the key compromise, not a smart-contract logic bug.

---

## Root cause

Not a Solidity bug but a **validator-key-compromise / operational-security failure**:

1. **Insufficient signature quorum vs. centralisation:** 9 validators, 5 required → compromising a bare
   majority was enough.
2. **Validator key hygiene:** keys were compromised (social engineering + a node operator signing
   arbitrary payloads for the Axie DAO) and not rotated.
3. **No anomaly/alerting** on out-of-band withdrawal IDs (2,000,000 / 2,000,001 were far beyond the
   legitimate sequence).

The on-chain bridge trusted that a quorum of validator signatures implied a genuine off-chain consensus
— which was the design — but the off-chain key custody made that assumption false.

---

## Preconditions

- Attacker controls ≥5-of-9 validator signing keys (achieved via compromise).
- Large liquidity held by the bridge on Ethereum (it held ~$625M).

---

## Diagrams

```mermaid
flowchart TD
    K["attacker compromises 5/9 validator keys (off-chain)"] --> FORGE["forge signatures over<br/>withdrawERC20For(2_000_000, attacker, WETH, 173_600)"]
    FORGE --> B["Ronin Bridge: withdrawERC20For(...)<br/>verifies ≥5 signatures ✓"]
    B --> OUT(["release 173,600 WETH + 25.5M USDC to attacker"])
    K --> FORGE2["withdrawERC20For(2_000_001, attacker, USDC, 25.5M)"]
    FORGE2 --> B

    style K fill:#fff3e0,stroke:#ef6c00
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker (holds 5 keys)
    participant V as Ronin Validators (9 total)
    participant B as Ronin Bridge (ETH)

    A->>V: (off-chain) sign withdrawal for attacker with 5 keys
    A->>B: withdrawERC20For(2_000_000, attacker, WETH, 173600, sigs)
    B->>B: verifySignatureThreshold(sigs) ✓ (5/9)
    B-->>A: 173,600 WETH
    A->>B: withdrawERC20For(2_000_001, attacker, USDC, 25.5M, sigs)
    B-->>A: 25.5M USDC
```

---

## Remediation

1. **Raise the quorum** (e.g. 5-of-9 → 7-of-9) and increase validator count / decentralisation so no
   small collusion can authorise withdrawals.
2. **Hardware-backed, isolated validator keys** (HSMs); never sign arbitrary payloads on a node
   operator's behalf.
3. **On-chain withdrawal caps + timelocks** so a single authorised request cannot drain everything
   instantly; large withdrawals require a delay + manual review.
4. **Sequence/ID anomaly detection:** reject withdrawal IDs wildly out of sequence (2,000,000 was).
5. **Operational monitoring** on the bridge's locked-asset delta.

---

## Fix

**Require signatures from at least 8 of the 9 validators before a withdrawal is honoured.**
`MainchainValidator.checkThreshold()` keeps its stored `num`/`denom` check and adds a floor in
code: the signer count must also reach 8/9 of `validatorCount`. The two floor values are internal
constants, so the storage layout, the constructor and the external interface do not change, and the
gateway (`MainchainGatewayManager`) is not touched.

```diff
     view
     returns (bool)
   {
-    return _voteCount.mul(denom) >= num.mul(validatorCount);
+    return _voteCount.mul(denom) >= num.mul(validatorCount)
+      && _voteCount.mul(MIN_QUORUM_DENOMINATOR) >= MIN_QUORUM_NUMERATOR.mul(validatorCount);
   }
 
+  // Quorum floor: at least 8 of every 9 validators must sign, whatever num/denom are set to.
+  uint256 constant MIN_QUORUM_NUMERATOR = 8;
+  uint256 constant MIN_QUORUM_DENOMINATOR = 9;
+
```

**Why it stops the exploit.** The attacker replays the same two `withdrawERC20For` requests with
the same 5 signatures from the compromised keys. `verifySignatures` still recovers 5 registered
validators, and the stored ratio still passes (5 × 9 ≥ 5 × 9), but the floor needs
`_voteCount × 9 ≥ 8 × validatorCount`: 45 < 72, so `checkThreshold(5)` returns false and
`require(verifySignatures(_hash, _signatures))` reverts with empty data, for the WETH request and
again for the USDC request. The bridge keeps its 173,612.98 WETH and 25,506,430.20 USDC; the
attacker gains 0 ETH and 0 USDC instead of 173,600 ETH and 25.5M USDC.

**Provenance.** Ronin's
[community alert](https://roninchain.com/blog/posts/community-alert-ronin-validators-6513cc78a5edc1001b03c366)
says the attacker held 5 of the 9 validator keys, that 5-of-9 had been chosen because some nodes
were stuck syncing, and that the team "increased the validator threshold from 5 to 8", with eight
out of nine as the threshold going forward. That response was a parameter change on the validator
contract plus replacing the compromised validators; the bridge got no code fix until the later V2
gateway with daily withdrawal limits. This patch is ours: the code form of that threshold change, a
fixed 8-of-9 floor that the stored quorum can no longer go below. It raises the number of keys an
attacker must steal from 5 to 8; it does not make key theft harmless. Key custody, more independent
validators and withdrawal caps or timelocks (remediation items 2–4 above) remain the defence against
an attacker who holds 8 keys.

**Verified with Foundry.** The patched source
([patch/src/MainchainValidator.sol](patch/src/MainchainValidator.sol)) is compiled with the
on-chain contract's exact compiler settings (solc 0.5.17, optimizer 200 runs) and etched over the
live `MainchainValidator` at the fork block
([patch/runtime/](patch/runtime/0x42b19dca30fd612b1757682c074497847f2b57e0.hex)).
[test/Ronin_patch.sol](test/Ronin_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-03-Ronin_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_forgedWithdrawalsDrainBridge` (control, original code) | PASS: stored quorum 5/9 with 9 validators; attacker gains 173,600 ETH and 25,500,000 USDC, the bridge loses 173,600 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: both requests revert; attacker gains 0 ETH and 0 USDC, the bridge keeps 173,612.98 WETH and 25,506,430.20 USDC |
| `test_patched_quorumFloorIsEightOfNine` (floor) | PASS: with 9 validators, `checkThreshold` refuses 5 and 7 signatures and accepts 8 and 9; stored `num`/`denom` unchanged |
| `test_patched_honestWithdrawalWithEightSignatures` (bridge still works) | PASS: after the 5 compromised signers are swapped for 9 new keys, 7 signatures are refused, 8 signatures pay out 1,000 USDC and 10 ETH to a user, and a reused withdrawal ID is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed validator contract. "Go to the fix" jumps to the floor check in
`checkThreshold`, where 5 signatures fall short of 8-of-9 and the withdrawal reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Ronin_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 14,442,834). Infura mainnet in `foundry.toml`.
- Result: `[PASS] testExploit()` — the two `withdrawERC20For` calls (with the compromised-key
  signatures) release 173,600 WETH and 25.5M USDC to the attacker.

> **Note:** the PoC only succeeds because it is replayed at the attack block with the genuine forged
> signatures; after the hack the validator set was replaced and these signatures would no longer reach
> quorum.

---

*Reference: Ronin Network / Sky Mavis bridge validator-key compromise, Mar 23 2022 (~$625M). FBI
attributed to DPRK Lazarus Group.*
