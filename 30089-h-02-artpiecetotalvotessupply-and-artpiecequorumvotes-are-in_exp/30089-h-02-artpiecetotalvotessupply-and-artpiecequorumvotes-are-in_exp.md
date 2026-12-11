# Revolution / Collective — art-piece quorum inflated by auctioned ERC721 voting power

> **Vulnerability classes:** vuln/governance/quorum-manipulation · vuln/arithmetic/precision-loss · genome: precision-loss · locked-funds · quorum-supply-drift

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_exp.sol](test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.md -->
<!-- date: 2023-12 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/governance` · `sector/nft` · `sector/token` · genome: `precision-loss` · `locked-funds` · `quorum-supply-drift`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — quorum for new art pieces is inflated by inaccessible auction NFT weight |
| **Protocol** | [Revolution Protocol / Collective](https://code4rena.com/reports/2023-12-revolutionprotocol) |
| **Vulnerable code** | `CultureIndex.createPiece` — `totalVotesSupply` / `quorumVotes` snapshot |
| **Bug class** | Quorum supply drift / inaccessible voting power counted |
| **Finding** | Code4rena 2023-12-revolutionprotocol · H-02 · #30089 |
| **Report** | [code4rena.com/reports/2023-12-revolutionprotocol](https://code4rena.com/reports/2023-12-revolutionprotocol) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.md) |
| **Status** | Confirmed (sponsor). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `createPiece` sets `totalVotesSupply` from `erc20.totalSupply()` + weighted `erc721.totalSupply()`.
2. The ERC721 currently held by `AuctionHouse` is included but **cannot vote** for that piece.
3. `quorumVotes` is computed from the inflated supply.
4. HARM: with 1000e18 accessible and weight-100 NFT on auction, honest 50% (500e18) fails the inflated 550e18 quorum (effective 55%).

---

## The vulnerable code

```solidity
newPiece.totalVotesSupply = _calculateVoteWeight(
    erc20VotingToken.totalSupply(),
    erc721VotingToken.totalSupply() // @> VULN: includes ERC721 on auction
);
newPiece.quorumVotes = (quorumVotesBPS * newPiece.totalVotesSupply) / 10_000; // @> VULN: inflated
```

**Fix:** subtract `erc721VotingToken.balanceOf(auctionHouse)` when snapshotting ERC721 supply.

---

## Root cause

Vote-supply snapshot ignores that the live auction NFT’s voting power is inaccessible: the auction house does not vote, and the eventual buyer is checkpoint-gated against pieces created before they held the token.

---

## Preconditions

- An ERC721 verbs token is mid-auction (balance sits in AuctionHouse) when a new piece is created.
- Impact is largest early (small ERC721 supply, high weight).

---

## Attack walkthrough

1. State: 1000e18 erc20, 1 NFT in AuctionHouse, weight=100, quorum BPS=5000.
2. `createPiece` → `totalVotesSupply=1100e18`, `quorumVotes=550e18`.
3. Accessible supply is still 1000e18.
4. Cast honest half (500e18) → **fails** inflated quorum.

---

## Diagrams

```mermaid
flowchart TD
    A["createPiece while NFT on auction"] --> B["totalSupply ERC721 includes auction NFT"]
    B --> C["totalVotesSupply = 1100e18"]
    C --> D["quorumVotes = 550e18"]
    E["accessible supply = 1000e18"] --> F["honest 50% = 500e18"]
    F --> G{"500e18 >= 550e18?"}
    G -->|"no"| H["quorum not reached"]
```

---

## Impact

Pieces created during an auction face a higher-than-configured quorum relative to votes that can actually be cast — unfair vs pieces created when no NFT is locked, and harder to advance to auction especially at launch.

---

## Fix

**Leave the NFTs held by the token minter out of the art piece's vote supply.** `createPiece`
subtracts `erc721VotingToken.balanceOf(erc721VotingToken.minter())` from the ERC721 supply it
snapshots, so both `totalVotesSupply` and the `quorumVotes` derived from it count only NFTs that
can vote. The PoC's mock token stands in for `VerbsToken` but had no minter, so the patched mock
gains VerbsToken's `minter` field and a setter, and the deployment setup in the `Exploit`
constructor points it at the AuctionHouse. The `CultureIndex` storage layout and interface, the
deployment order and `run()` are unchanged.

```diff
     mapping(uint256 => address) public ownerOf;
+    address public minter; // FIX: as in VerbsToken, the minter is the AuctionHouse
 
+    function setMinter(address minter_) external {
+        minter = minter_;
+    }
+
     ...
     function createPiece() external returns (uint256 pieceId) {
         ...
         newPiece.totalVotesSupply = _calculateVoteWeight(
             erc20VotingToken.totalSupply(),
-            erc721VotingToken.totalSupply() // @> VULN: includes ERC721 on auction — inaccessible voting power
+            erc721VotingToken.totalSupply() - erc721VotingToken.balanceOf(erc721VotingToken.minter()) // FIX: the minter's (AuctionHouse's) NFTs cannot vote
         );
     ...
     constructor() {
         ...
         auctionHouse = address(new AuctionHouse());
+        erc721.setMinter(auctionHouse); // protocol wiring: the AuctionHouse is the token minter
```

**Why it stops the exploit.** The harm is the inflated snapshot: with 1000e18 ERC20 supply and one
weight-100 NFT sitting in the AuctionHouse, the vulnerable `createPiece` records a 1100e18 vote
supply and a 550e18 quorum, so an honest 500e18 (50% of what can vote) fails. With the fix the
NFT count is `1 - 1 = 0`: the piece records 1000e18 and a 500e18 quorum. The run's check that it
got the inflated 1100e18 (`require(totalVotesSupply == expectedInflated, ...)`) reverts with
`inflated totalVotesSupply` and the run is rolled back. Replaying the same steps on the patched
code, the honest 500e18 vote reaches quorum.

**Provenance.** The sponsor confirmed the finding, and the judge notes it received its own fix,
separate from the one for #409. Revolution's shipped `CultureIndex`
([`quorumVotesForPiece`](https://github.com/collectivexyz/revolution-protocol/blob/0bfc57985bbe1d61b637747e9db06165bfb92b0d/packages/revolution/src/culture-index/CultureIndex.sol#L693-L732))
subtracts the token votes held by `votingPower.getTokenMinter()`, the ERC721's `minter()` (the
AuctionHouse), from the vote supply before applying `quorumVotesBPS`. The fix commit itself is not
recoverable because the public repository's history was later squashed, so the link is to the
current code. The audit recommendation subtracts `erc721VotingToken.balanceOf(auctionHouse)` and
needs a new `auctionHouse` field in `CultureIndex`. The patch subtracts where the recommendation
does, so both the stored supply and the quorum are corrected, and finds the AuctionHouse the way
the shipped code does, through the token's minter. The shipped code also moved the quorum into a
vote-time view over past checkpoints. That change is the fix for the separate same-block issue
(#409) and is not modelled here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.sol](patch/src/test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.sol);
[test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_patch.sol](test/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `totalVotesSupply` 1100e18, quorum 550e18, the honest 500e18 fails quorum |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `inflated totalVotesSupply`, no piece created; the same steps give `totalVotesSupply` 1000e18 and quorum 500e18, and the 500e18 vote reaches quorum |
| `test_patched_quorumCountsVotableNFTs` (functionality) | PASS: no NFTs gives 1000e18 / 500e18; one NFT sold and one on auction gives 1100e18 / 550e18 (549e18 fails, 550e18 passes); no auction counts both NFTs (1200e18 / 600e18) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `CultureIndex`. "Go to the fix" stops on the line that subtracts the
minter's NFT from the snapshotted supply.

---

## How to reproduce

```bash
cd evm-hack-registry/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in_exp
forge test -vvv
```

---

## Sources

- [AuditVault finding #30089](https://github.com/Auditware/AuditVault/blob/main/findings/30089-h-02-artpiecetotalvotessupply-and-artpiecequorumvotes-are-in.md)
- [Code4rena report 2023-12-revolutionprotocol](https://code4rena.com/reports/2023-12-revolutionprotocol)
- Reduced from [code-423n4/2023-12-revolutionprotocol@d42cc62b](https://github.com/code-423n4/2023-12-revolutionprotocol/blob/d42cc62b873a1b2b44f57310f9d4bbfdd875e8d6/packages/revolution/src/CultureIndex.sol) `createPiece`
