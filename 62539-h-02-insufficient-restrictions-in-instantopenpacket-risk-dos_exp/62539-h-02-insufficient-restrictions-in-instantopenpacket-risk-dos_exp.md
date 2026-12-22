# RipIt: Two same-block INSTANT_OPEN_PACKET requests for a packetType with only 1 bundle both pass 

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos.md -->

## Root cause

Two same-block INSTANT_OPEN_PACKET requests for a packetType with only 1 bundle both pass the request-time check; the first VRF fulfillment pops the bundle and serves user1, but user2's fulfillRandomWords reverts (NoAvailableCardBundles) and, per Chainlink's no-retry-on-revert semantics, user2's packet is permanently stuck/unopenable (1 locked Packet NFT frozen).

```solidity
    function instantOpenPacket(uint256 packetId, uint256 packetType, address owner) external {
        if (msg.sender != packetNFTAddress) revert UnauthorizedCaller();

        if (packetTypeToCardBundles[packetType].length == 0) revert InsufficientCardBundles(); // @> request-time check does NOT reserve/decrement a bundle: two same-block requests both pass while only one bundle exists (TOCTOU DoS)

        // Request randomness from Chainlink VRF
```

## Why it's exploitable here

Two same-block INSTANT_OPEN_PACKET requests for a packetType with only 1 bundle both pass the request-time check; the first VRF fulfillment pops the bundle and serves user1, but user2's fulfillRandomWords reverts (NoAvailableCardBundles) and, per Chainlink's no-retry-on-revert semantics, user2's packet is permanently stuck/unopenable (1 locked Packet NFT frozen).

## Attack path

```mermaid
flowchart TD
  S0["Store packet NFT address"]
  S1["Admin adds a card bundle"]
  S2["Check only bundle count is nonzero"]
  S3["Request VRF randomness"]
  S4["VRF request helper"]
  H["Two same-block INSTANT_OPEN_PACKET requests for a packetType with only"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L121** — Store packet NFT address: Setup: constructor wires the Packet NFT contract address used when packets are opened.
2. **L125** — Admin adds a card bundle: Setup: admin registers a card bundle for a `packetType`; the target type is given only one bundle.
3. **L137** — Check only bundle count is nonzero: Root-cause: request-time check only rejects zero bundles and reserves nothing per in-flight request, so two same-block requests both pass with only 1 bundle.
4. **L140** — Request VRF randomness: Kicks off a Chainlink VRF request for the packet; both same-block requests reach here since neither reserved the lone bundle.
5. **L147** — VRF request helper: Setup: internal helper that submits the VRF randomness request and returns its `requestId`.
6. **L158** — VRF fulfillment callback: The VRF callback that pops a bundle and serves the user; the second user's callback finds no bundle left and reverts.
7. **L169** — Mark request fulfilled: Marks the request done for the served user; the reverting second callback never reaches here, so that packet stays permanently stuck.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Two same-block INSTANT_OPEN_PACKET requests for a packetType with only 1 bundle both pass the request-time check; the first VRF fulfillment **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reserve a card bundle for every pending instant-open request.** `CardAllocationPool` gets one
new mapping, `pendingRequests` (packet type to VRF requests not yet fulfilled), on the free line
after its last state variable. `instantOpenPacket` accepts a request only while there are more
bundles than pending requests and then reserves one; `fulfillRandomWords` releases the
reservation after it takes the bundle. Existing state variables, the external interface and the
line numbers of the vulnerable code are unchanged.

```diff
     mapping(address => uint256) public cardsDelivered;
     uint256 public fulfilledCount;
-
+    mapping(uint256 => uint256) public pendingRequests; // FIX: packetType => VRF requests not yet fulfilled
     event PacketOpened(uint256 requestId, address owner, uint256 numCards);
 
     function instantOpenPacket(uint256 packetId, uint256 packetType, address owner) external {
         if (msg.sender != packetNFTAddress) revert UnauthorizedCaller();
-
-        if (packetTypeToCardBundles[packetType].length == 0) revert InsufficientCardBundles(); // @> request-time check does NOT reserve/decrement a bundle: two same-block requests both pass while only one bundle exists (TOCTOU DoS)
 
+        if (packetTypeToCardBundles[packetType].length <= pendingRequests[packetType]) revert InsufficientCardBundles(); // FIX: each pending request already holds one bundle, so a new request needs a free one
+        pendingRequests[packetType] += 1; // FIX: reserve a bundle for this request until VRF fulfills it
         // Request randomness from Chainlink VRF
         uint256 requestId = requestRandomWords(packetType);
 
         // Select random cards using the provided randomness
         uint256[] memory selectedCards = selectRandomCards(cardBundles, randomWords[0]);
-
+        pendingRequests[request.packetType] -= 1; // FIX: the reserved bundle has now been taken
         // deliver the selected cards to the owner (delivery modeled via counter + event)
         request.fulfilled = true;
```

**Why it stops the exploit.** The attack needs two VRF requests for a packet type that has one
bundle. With the fix, user1's request reserves that bundle (`pendingRequests` = 1), so user2's
request in the same block fails the check `1 <= 1` and reverts with `InsufficientCardBundles`
before any randomness is requested. No callback is left that could revert on an empty pool, user2
is never left with an unopenable packet, and the attack ends with 0 LOCKED-PACKET instead of 1.
When enough bundles exist, concurrent requests are all accepted and served.

**Provenance.** This follows Pashov Audit Group's recommendation for H-02 in the
[RipIt security review](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-04-25.md):
make `instantOpenPacket` refuse more requests than there are bundles for the packet type. The
report marks the finding Resolved at fixes-review commit `2c22ac3` of `ripdotfun/rip-it-core`, a
repository that is not public, so the shipped code could not be compared. The counter of pending
requests is our implementation of the recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos.sol](patch/src/test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos.sol);
[test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_patch.sol](test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_secondFulfillmentReverts_locksUser2Packet` (control, original code) | PASS: user1 served, user2's fulfillment reverts, 1 locked packet at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts with `InsufficientCardBundles`; no VRF request for user2, 0 locked packets, user1 still gets 3 cards |
| `test_patched_concurrentRequestsServedWhenBundlesSuffice` (functionality) | PASS: with 2 bundles, two same-block requests are both fulfilled (3 cards each), `pendingRequests` back to 0 |
| `test_patched_refusedRequestSucceedsAfterRestock` (functionality) | PASS: user2's refused request succeeds after a bundle is added |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the second pass through the bundle
check, where user2's request is refused.
