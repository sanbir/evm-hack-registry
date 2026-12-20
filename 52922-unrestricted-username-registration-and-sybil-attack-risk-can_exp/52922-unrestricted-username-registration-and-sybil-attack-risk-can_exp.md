# Ludex Labs: one address registers every free username

> **Vulnerability classes:** `vuln/logic/missing-validation` · `vuln/input-validation/missing`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52922-unrestricted-username-registration-and-sybil-attack-risk-can.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | alice, bob, and charlie are owned by one address. The legitimate user cannot register alice |
| **Vulnerable contract** | `Riskiit.registerPlayer` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`registerPlayer` keys a username only by the string. It never records that `msg.sender` already registered, and it stores `isOldEnough` without checking it. One address registers alice, bob, and charlie. The third call passes `isOldEnough = false`. A second user who then calls `registerPlayer("alice")` reverts with `taken`.

## The vulnerable code

```solidity
require(ownerOf[username] == address(0), "taken");
lastAgeFlag = isOldEnough;
ownerOf[username] = msg.sender; // @> VULN: no per-sender cap; one address registers every free name
registrationCount[msg.sender] += 1;
```

The Cantina fix requires one registration per sender and a 65-byte age signature. The control contract reverts the second name from the same sender with `one name`.

## Root cause

Uniqueness is the username, not the account. The age boolean is an input, not a signature check. The function is public, so the sniping does not need a privileged role.

## Preconditions

- The names alice, bob, and charlie are unregistered.
- No backend signature is required. That is the deployed behavior the report describes, before PR 49.

## Attack walkthrough

1. The attacker calls `registerPlayer("alice", true, "")`.
2. The name check passes. `isOldEnough` is stored and ignored.
3. `ownerOf["alice"]` becomes the attacker.
4. The same address registers bob, then charlie with `isOldEnough` false.
5. The victim's `registerPlayer("alice")` reverts.
6. `registrationCount` for the attacker is 3.

## Diagrams

```mermaid
flowchart TD
    A["One address calls registerPlayer alice"] --> B["Name is free so the check passes"]
    B --> C["VULN ownerOf alice is that address"]
    C --> D["Same address also takes bob and charlie"]
    D --> E["Victim registerPlayer alice reverts taken"]
```

## Impact

A permissionless caller occupies every name they care about, including a call that claims to be under age. The user who should own alice cannot register it. Referral or KYC assumptions that treat one address as one player do not hold.

## Remediation

Reject a second registration from the same `msg.sender`, and require a backend age signature instead of a caller-supplied bool. That is what the control enforces.

## Fix

**Require an ageSigner signature and one registration per sender.** `registerPlayer` recovers an EIP-191 signature over `msg.sender` and checks it against `AGE_SIGNER`, then rejects a second name from the same address. Storage of `ownerOf`, `registrationCount`, and `lastAgeFlag` is unchanged; `hasRegistered` is appended. The external signature stays `registerPlayer(string,bool,bytes)`. This is the fix Ludex Labs shipped for this finding ([Cantina report](https://cdn.cantina.xyz/reports/cantina_riskiit_february2025.pdf): "Fixed in PR 49"; Cantina: users must provide a valid `ageSigner` signature given after KYC).

```diff
     mapping(string => address) public ownerOf;
     mapping(address => uint256) public registrationCount;
     bool public lastAgeFlag;
+    mapping(address => bool) public hasRegistered;
+    // Reduction stand-in for the protocol's KYC backend key. A constant, not
+    // msg.sender: Exploit deploys Riskiit, so a constructor-set signer would be the attacker.
+    address public constant AGE_SIGNER = 0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf;
 
-    function registerPlayer(string calldata username, bool isOldEnough, bytes calldata) external {
+    function registerPlayer(string calldata username, bool isOldEnough, bytes calldata ageSig) external {
         require(bytes(username).length != 0, "empty");
+        require(_ageSignerOf(msg.sender, ageSig) == AGE_SIGNER, "age sig");
+        require(!hasRegistered[msg.sender], "one name");
         require(ownerOf[username] == address(0), "taken");
         lastAgeFlag = isOldEnough;
-        ownerOf[username] = msg.sender; // @> VULN: no per-sender cap; one address registers every free name
+        ownerOf[username] = msg.sender;
+        hasRegistered[msg.sender] = true;
         registrationCount[msg.sender] += 1;
     }
+
+    function _ageSignerOf(address player, bytes calldata sig) internal pure returns (address) {
+        if (sig.length != 65) return address(0);
+        bytes32 r;
+        bytes32 s;
+        uint8 v;
+        assembly {
+            r := calldataload(sig.offset)
+            s := calldataload(add(sig.offset, 32))
+            v := byte(0, calldataload(add(sig.offset, 64)))
+        }
+        if (v < 27) v += 27;
+        bytes32 digest =
+            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", keccak256(abi.encodePacked(player))));
+        return ecrecover(digest, v, r, s);
+    }
```

**Why it stops the exploit.** The attack's first call is `registerPlayer("alice", true, "")`. Empty bytes are not a 65-byte `AGE_SIGNER` signature, so the call reverts with `age sig`. `run()` reverts with it: `ownerOf["alice"]`, `ownerOf["bob"]`, and `ownerOf["charlie"]` stay empty, `registrationCount` for the attacker stays 0, and the legitimate user is not blocked. A signed sender can still take one free name; a second name from that sender reverts with `one name`.

**Provenance.** The Cantina report records Ludex Labs' fix as PR 49 and Cantina's retest as a required `ageSigner` signature after KYC. Finding 3.3.1 notes that the shipped signature checks only `msg.sender`, not the username. PR 49 is not in a public repository and the live implementation is unverified, so this patch implements that confirmed check rather than a verbatim commit. `AGE_SIGNER` is a constant (`0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf`) because the PoC's `Exploit` deploys `Riskiit`; a constructor-set signer would be the attacker. The one-name cap is the finding's uniqueness recommendation and the `isRegistered` check Ludex shipped for finding 3.4.1. The PoC's existing `RiskiitFixed` control is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/52922-unrestricted-username-registration-and-sybil-attack-risk-can.sol](patch/src/test/52922-unrestricted-username-registration-and-sybil-attack-risk-can.sol); [test/52922-unrestricted-username-registration-and-sybil-attack-risk-can_patch.sol](test/52922-unrestricted-username-registration-and-sybil-attack-risk-can_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_address_snipes_three_names` (control, original code) | PASS: one address owns alice, bob, and charlie; the legitimate user is blocked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `age sig`; alice, bob, and charlie stay free; victim not blocked |
| `test_patched_signedPlayerRegistersOneName` (honest registration) | PASS: a signed player takes one name; a second name reverts `one name`; another signed sender can take a different name |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `registerPlayer`. "Go to the fix" stops on the signature check that now reverts.

## How to reproduce

```bash
cd 52922-unrestricted-username-registration-and-sybil-attack-risk-can_exp
forge test -vv
```

`test_exploit_one_address_snipes_three_names` asserts three names on one address and a blocked victim. `test_control_one_name_per_sender_and_age_sig` asserts the second name from the same sender reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52922-unrestricted-username-registration-and-sybil-attack-risk-can.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_riskiit_february2025.pdf
- The finding quotes the PoC. No separate commit was published in the report. The reduction keeps `registerPlayer(string,bool,bytes)` as quoted.
