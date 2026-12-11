# PenguinGotchi: the activity roll is the caller's salt

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/access-control/missing-modifier · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | PenguinGotchi |
| **Finding** | Shieldify H-01, AuditVault 57907 |
| **Vulnerable code** | `Game.doActivity` roll |
| **Harm** | The caller submits a salt whose roll is under 50 and receives 1000. A committed seed the caller cannot set rolls 99 and pays 0 |
| **Chain** | local synthetic |

## TL;DR

`doActivity` sets the roll to `keccak256(penguinId, block.timestamp, salt) % 100`. Salt is a caller argument. The signature check accepts a standing 4 byte blob from an authorized caller and has no expiry, so it does not constrain the salt. The attacker hashes the same inputs locally, skips every salt at or above 50, and submits the first salt under 50. The game pays 1000. Replacing the hash with `keccak256(committedSeed, penguinId)` for seed 1 and penguin 1 rolls 99 and pays 0.

## The vulnerable code

```solidity
// @> VULN: roll is keccak(penguinId, block.timestamp, salt), and the caller chooses salt
lastRoll = uint256(keccak256(abi.encodePacked(penguinId, block.timestamp, salt))) % PERCENT;
if (lastRoll < SUCCESS) {
    paid = 1000 ether;
    token.transfer(msg.sender, paid);
}
```

The fix replaces the caller-chosen salt with a seed the caller cannot set.

## Root cause

Every input to the hash is known before the call. `block.timestamp` is the timestamp of the transaction the caller is building, and salt is theirs. They can discard a losing salt and submit a winning one. The signature does not expire and does not cover the salt, so the same authorization works for the salt they just selected.

## Preconditions

Penguin id is 1. Success is a roll under 50. The reward pot is 1000 ether. The caller is authorized and passes the standing signature `0x01020304`. The search tries salts `bytes32(0)` upward and stops at the first preview under 50. `run()` does not warp. The timestamp is whatever block the call executes in, and the preview uses that same timestamp.

## Attack walkthrough

1. The game is minted 1000 and the caller is authorized.
2. The caller hashes `(penguinId, block.timestamp, salt)` for successive salts.
3. The first preview under 50 is stored and submitted to `doActivity`.
4. The game writes that same roll and, because it is under 50, transfers 1000 to the caller.
5. The caller's balance is 1000.

The control ignores salt. `keccak256(uint256(1), penguinId)` for penguin 1 is 99, which is not under 50, so the payout is 0 and the 1000 stays in the game.

## Diagrams

```mermaid
flowchart TD
    A["Standing signature authorizes the caller and ignores salt"] --> B["Caller previews keccak of penguin, timestamp, and salt"]
    B --> C["First salt whose roll is under 50 is kept"]
    C --> D["VULN: doActivity stores that same roll"]
    D --> E["Roll is under 50, so 1000 is paid"]
    E --> F["Caller holds 1000"]
    F --> G["Control uses a committed seed, rolls 99, and pays 0"]
```

## Impact

The caller receives 1000 by choosing the salt, instead of taking the chance the activity is supposed to have. Any later activity that pays on this roll can be taken the same way. The committed-seed control pays nothing for the same call shape.

## Fix

**Roll the activity from a VRF word delivered after the request, not from the caller's salt.**
`doActivity` keeps its signature and its `validSignature` check, but it no longer computes a roll:
it records a randomness request (caller and penguin) and returns 0. The roll and the payout move to
`rawFulfillRandomWords`, which only the VRF coordinator can call. The old storage layout is
unchanged; the request state is appended after it.

```diff
     {
-        // @> VULN: roll is keccak(penguinId, block.timestamp, salt), and the caller chooses salt
-        lastRoll = uint256(keccak256(abi.encodePacked(penguinId, block.timestamp, salt))) % PERCENT;
-        // FIX: use a committed seed the caller cannot set
+        // FIX: no roll from caller-known inputs. doActivity only requests a VRF word.
+        uint256 requestId = ++lastRequestId; // stands for VRF_COORDINATOR.requestRandomWords(...)
+        requestPlayer[requestId] = msg.sender;
+        requestPenguin[requestId] = penguinId;
+        salt; // salt and block.timestamp no longer decide the outcome
+        paid = 0; // the reward is paid in rawFulfillRandomWords, after the request is mined
+    }
+
+    // FIX: VRF callback. Only the coordinator delivers the word, in a later transaction.
+    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) external {
+        require(msg.sender == VRF_COORDINATOR, "only coordinator");
+        address player = requestPlayer[requestId];
+        require(player != address(0), "unknown request");
+        delete requestPlayer[requestId];
+        lastRoll = uint256(keccak256(abi.encodePacked(requestPenguin[requestId], randomWords[0]))) % PERCENT;
         if (lastRoll < SUCCESS) {
-            paid = 1000 ether;
-            paidOut = paid;
-            token.transfer(msg.sender, paid);
+            paidOut = 1000 ether;
+            token.transfer(player, 1000 ether);
         }
     }
+
+    // FIX: Chainlink VRF v2 coordinator (Ethereum) and the pending requests, appended after the old layout.
+    address public constant VRF_COORDINATOR = 0x271682DEB8C4E0901D1a1550aD2e64D568E69909;
+    uint256 public lastRequestId;
+    mapping(uint256 => address) public requestPlayer;
+    mapping(uint256 => uint256) public requestPenguin;
 }
```

**Why it stops the exploit.** The attack works because every input of the roll is known inside the
transaction that is paid: the attacker previews `keccak256(penguinId, block.timestamp, salt)` and
submits only a winning salt. With the fix, the transaction the attacker controls only opens a
request; the roll uses a word the coordinator delivers in a later transaction, which the caller
cannot preview, choose or supply (`rawFulfillRandomWords` from any other sender reverts with
`only coordinator`). In the PoC the attacker still finds a salt the old code would pay, but
`doActivity` returns 0, so the run's `require(paid == REWARD)` reverts with `reward was not paid`
and the attacker holds 0 FISH. Funded outside the reverting run, the same call leaves the 1000 FISH
in the game and only a pending request.

**Provenance.** Shieldify's recommendation for H-01: use Chainlink VRF, or add an expiry to the
signatures to make the attack harder. The team's response is "Fixed" (the report's fix review
commit is `dc13e67` of `WebitLabs/pengu-sc`), but that repository is not public, so the shipped
code could not be checked. The patch follows the VRF recommendation as a request/fulfill split. On
this synthetic chain there is no coordinator contract, so the request is recorded in place of
`requestRandomWords`, and the callback accepts only the Chainlink VRF v2 Ethereum coordinator
address. Signature expiry alone is not used: inside its validity window the caller still picks the
salt. The PoC's control contract `GameFixed` hashes a constant committed seed; a constant seed is
public too, so the patch does not copy it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n.sol](patch/src/test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n.sol);
[test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n_patch.sol](test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attackerPicksTheWinningSalt` (control, original code) | PASS: the first salt previewed under 50 is submitted and pays 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `reward was not paid`, attacker holds 0; with the pot funded outside the run, the winning salt pays 0, the game keeps 1000 and the caller cannot fulfill its own request (`only coordinator`) |
| `test_patched_vrfWordSettlesTheActivity` (functionality) | PASS: a request settled with a losing word pays 0, one settled with a winning word pays the requester 1000, a settled request cannot be settled again, unauthorized callers still revert with `signer` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed game. "Go to the fix" stops in `doActivity`, where the call now only
records a randomness request.

## How to reproduce

```bash
cd 57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n_exp
forge test -vv
```

`run()` does not warp. The control asserts the committed seed rolls 99 and pays 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/PenguinGotchi-Security-Review.md
- Reviewed tree: https://github.com/WebitLabs/pengu-sc/blob/cd9e0fd078f55dbd1067be0fd4b25002ac59a425/src/PenguinManager.sol
