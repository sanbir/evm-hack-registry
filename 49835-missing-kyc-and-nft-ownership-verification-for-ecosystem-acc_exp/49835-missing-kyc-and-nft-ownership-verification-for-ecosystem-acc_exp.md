# One World — joinDAO mints the only membership with no KYC and no ecosystem NFT

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/access-control/missing-modifier`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc_exp.sol](test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an account with no KYC and no ecosystem NFT mints the only DAO membership and fills the tier |
| **Protocol** | One World `MembershipFactory.joinDAO` |
| **Vulnerable code** | `membership.mint` after the price transfer, with no identity check |
| **Bug class** | Product KYC and NFT gates exist only off-chain |
| **Finding** | CodeHawks — One World, 6–13 Nov 2024 · id 49835 |
| **Report** | [CodeHawks contest](https://codehawks.cyfrin.io/c/2024-11-one-world) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Joining the ecosystem is supposed to require KYC and an ecosystem NFT. `joinDAO` checks the tier index and the remaining supply, pulls the price, and mints. It never reads `OWPIdentity` and never reads the NFT balance.

An unverified account approves 100 OWP, calls `joinDAO` on the only tier, and receives membership id balance 1. `tierMinted` becomes 1, so a later verified user finds the tier full. The fixed factory reverts with `KYC` and then with `ecosystem NFT`.

## The vulnerable code

```solidity
require(tierAmount > tierMinted, "Tier full.");
uint256 price = tierPrice;
uint256 platformFees = (20 * price) / 100;
tierMinted += 1;
currency.transferFrom(msg.sender, owpWallet, platformFees);
currency.transferFrom(msg.sender, daoMembershipAddress, price - platformFees);
membership.mint(msg.sender, 1); // @> VULN: no KYC check and no ecosystem-NFT check
```

```diff
 function joinDAO(address daoMembershipAddress, uint256 tierIndex) external {
+    require(identity.isKYC(msg.sender), "KYC");
+    require(ecosystemNft.balanceOf(msg.sender) > 0, "ecosystem NFT");
     require(noOfTiers > tierIndex, "Invalid tier.");
```

## Attack walkthrough

1. `OWPIdentity.isKYC` is false and the ecosystem NFT balance is 0.
2. The caller approves 100 OWP and calls `joinDAO` for tier 0. The tier cap is 1.
3. The factory pulls 20 OWP to the platform wallet and 80 OWP to the DAO.
4. It mints one membership. The tier is now full.

## Diagrams

```mermaid
flowchart TD
  A["Caller has no KYC and no ecosystem NFT"] --> B["joinDAO checks only the tier cap and the price"]
  B --> C["100 OWP is pulled"]
  C --> D["Membership is minted"]
  D --> E["The single tier slot is gone"]
```

## Impact

Anyone who can pay the tier price receives a membership the product restricts to KYC'd NFT holders. With a cap of one, that caller also consumes the seat a verified user was supposed to get.

## Fix

**Require KYC and an ecosystem NFT before joinDAO mints a membership.** `joinDAO` now begins
with two checks: `OWPIdentity.isKYC(msg.sender)` must be true and the caller's ecosystem NFT
balance must be non-zero. The tier, price and mint logic, the storage layout and the external
interface are unchanged; the only other edit is the comment on the `mint` line.

```diff
     function joinDAO(address daoMembershipAddress, uint256 tierIndex) external {
+        require(identity.isKYC(msg.sender), "KYC"); // FIX: only KYC-verified accounts may join
+        require(ecosystemNft.balanceOf(msg.sender) > 0, "ecosystem NFT"); // FIX: and only ecosystem NFT holders
         require(daoMembershipAddress == dao, "dao");
         require(noOfTiers > tierIndex, "Invalid tier.");
         require(tierAmount > tierMinted, "Tier full.");
@@
         tierMinted += 1;
         currency.transferFrom(msg.sender, owpWallet, platformFees);
         currency.transferFrom(msg.sender, daoMembershipAddress, price - platformFees);
-        membership.mint(msg.sender, 1); // @> VULN: mint with no KYC check and no ecosystem-NFT ownership check
+        membership.mint(msg.sender, 1); // mint is reached only by KYC-verified ecosystem NFT holders
     }
```

**Why it stops the exploit.** The attack relies on `joinDAO` accepting any caller who can pay.
With the fix, the exploit contract (no KYC record, no ecosystem NFT) is rejected on the first
line of `joinDAO` with `KYC`, before `tierMinted` is incremented and before any OWP is pulled.
The revert unwinds `run()`: no membership is minted, the caller keeps its 100 OWP, the platform
wallet and the DAO receive nothing, and the tier's single seat stays free for a verified user.

**Provenance.** The fix follows the finding's recommendation: enforce KYC and NFT ownership in
the contract, not only in the front end
([AuditVault 49835](https://github.com/Auditware/AuditVault/blob/main/findings/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.md)).
No One World fix commit or redeployed `MembershipFactory` was found; the contest repository is a
snapshot, and Cyfrin's earlier private report for the project has no KYC finding. The two checks
are the same ones the PoC's own `MembershipFactoryFixed` uses. In the real code the identity is
`OWPIdentity`, a non-transferable ERC-1155 minted only by `MINTER_ROLE`; this PoC models it as a
plain `isKYC` mapping.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.sol](patch/src/test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.sol);
[test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc_patch.sol](test/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unverified_user_takes_the_only_membership` (control, original code) | PASS: the unverified caller gets membership balance 1, `tierMinted` = 1, 20 OWP to the wallet and 80 OWP to the DAO |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `KYC`; membership 0, `tierMinted` 0, the caller keeps 100 OWP, wallet and DAO receive 0 |
| `test_patched_verifiedHolderJoins` (functionality) | PASS: a KYC-verified NFT holder joins, gets membership 1, pays 20 OWP fee and 80 OWP to the DAO |
| `test_patched_bothChecksRequired` (functionality) | PASS: KYC without the NFT reverts with `ecosystem NFT`, the NFT without KYC reverts with `KYC`; the seat stays free |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the KYC check that now reverts.

## Sources

- [AuditVault 49835](https://github.com/Auditware/AuditVault/blob/main/findings/49835-missing-kyc-and-nft-ownership-verification-for-ecosystem-acc.md)
- [CodeHawks One World, November 2024](https://codehawks.cyfrin.io/c/2024-11-one-world)
- [Contest repo](https://github.com/Cyfrin/2024-11-one-world) — `contracts/dao/MembershipFactory.sol` `joinDAO`
