# DAGrow — a retired registry hands out live users' ids, and the still-whitelisted claim gateway pays their pre-sale rewards to the new holder

> **Vulnerability classes:** vuln/access-control/reward-claim-missing-owner-check · vuln/registry/cross-registry-id-collision · vuln/deployment/retired-contract-still-whitelisted
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,708,455 (the parent of the attack block) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **101,260.79 DAGR** of 76 users' pre-sale rewards, drained over 48 transactions, of which **5,434.99 USDT** was cashed out. This transaction takes **1,400.945998994836220383 DAGR** from the owners of ids 619–625 and sells it for **1,454.113374 USDT**; after repaying the 350 USDT flash loan the attacker nets **1,104.113374 USDT**, and the reward vault is left **1,330.898699045094409364 DAGR** lighter once the pool's 5% fee returns. The figures match the attack transaction to the wei. |
| **Vulnerable contract(s)** | Retired claim gateway [`0xA50C34eD2C7D373f5F0B55aB0e3ec1D244AA96eB`](https://etherscan.io/address/0xa50c34ed2c7d373f5f0b55ab0e3ec1d244aa96eb) (proxy, not verified) — `claimAllRewards(nftId)` resolves the caller's id against the **retired** registry; pre-sale ledger [`0x41E87F6876Ea36D0b428763FD71EC9d43C71810E`](https://etherscan.io/address/0x41e87f6876ea36d0b428763fd71ec9d43c71810e) (proxy, not verified) — pays that id's rewards without checking the caller owns the position |
| **Victim(s)** | The 76 pre-sale users of the live registry [`0x9C9D16F619Ef4D5a755c63F49108D701A2147901`](https://etherscan.io/address/0x9c9d16f619ef4d5a755c63f49108d701a2147901) whose accrued rewards were claimed out from under them (this tx: ids 619–625), and the reward vault [`0x235f7326d0f1c0d0945af892fA775d099501D7A9`](https://etherscan.io/address/0x235f7326d0f1c0d0945af892fa775d099501d7a9) that funds them |
| **Attacker** | [`0x7200780678421898143049e9719f0400169e380e`](https://etherscan.io/address/0x7200780678421898143049e9719f0400169e380e) · attack contract [`0x0355af5bd7ec083d35916bcf6154757d74c8dc9e`](https://etherscan.io/address/0x0355af5bd7ec083d35916bcf6154757d74c8dc9e) |
| **Attack tx** | [`0x1118e797bad9bc051d4c461e1f7a6a35910f285c34d53fdcc2a29b6492fc31af`](https://etherscan.io/tx/0x1118e797bad9bc051d4c461e1f7a6a35910f285c34d53fdcc2a29b6492fc31af) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,708,455** (parent of the attack block) / 2026-12-25 |

## TL;DR

DAGrow numbers its users `1, 2, 3, …` in a registry, and the pre-sale ledger stores every position and its rewards under that number. In May 2026 the project moved to a new registry, copying the 618 users of the old one; both registries agreed up to id 618, and from then on new users joined only the live registry (864 at the attack block).

Two pieces of the old deployment stayed switched on: **anyone could still register in the retired registry for 50 USDT**, and the **retired claim gateway was still whitelisted in the ledger**. `claimAllRewards(nftId)` on that gateway asks the *retired* registry who the caller is, then tells the ledger to pay the rewards of that user id to the caller — and the ledger trusts the gateway, never comparing the caller against the owner of the position. The next id the retired registry handed out was **619**, which in the live ledger is **somebody else's** position. So a fresh 50-USDT registration mints an id that owns an existing user's accrued rewards.

In one transaction the attacker flash-borrows 350 USDT (seven registrations' worth) from Balancer, registers seven times to receive ids 619–625, and claims each through the gateway — the vault pays out the DAGR of the live users holding those same ids (1,400.945998994836220383 DAGR across the seven). The DAGR is sold in the project's DAGR/USDT pool for 1,454.113374 USDT, the flash loan is repaid, and 1,104.113374 USDT is left. No price is manipulated; the pool is only where the reward tokens are cashed out. Repeated across 48 transactions this drained **101,260.79 DAGR of 76 users' rewards, of which 5,434.99 USDT was cashed out** (this transaction: 1,454.11 USDT).

## The call

The retired registration is still open at the 50-USDT fee, and it keeps counting ids straight past 618 into the range the live ledger has already allocated:

```solidity
// Retired registration (still live) — regUser(), conceptually:
function regUser(string referrer, string name) external {
    USDT.transferFrom(msg.sender, treasury, registrationFee());  // 50 USDT
    uint256 id = OLD_REGISTRY.userCounter() + 1;                 // @> next id = 619, 620, … — live users' ids
    OLD_REGISTRY.register(id, msg.sender, name);                 // @> caller now "is" user `id` in the RETIRED registry
}
```

The retired gateway then resolves identity from that retired registry and has the ledger pay "that user's" rewards to the caller — with no check that the caller owns the live position:

```solidity
// Retired claim gateway — claimAllRewards(nftId), conceptually:
function claimAllRewards(uint256 nftId) external {
    uint256 userId = OLD_REGISTRY.userOf(msg.sender).userId;    // @> id read from the RETIRED registry (619…)
    LEDGER.claimAllRewards(userId, msg.sender);                 // @> pays live-ledger position `userId` to the caller
}

// Pre-sale ledger — claimAllRewards(userId, to), conceptually:
function claimAllRewards(uint256 userId, address to) external {
    require(whitelisted[msg.sender], "gateway only");           // @> retired gateway is STILL whitelisted
    uint256 amount = portfolio[userId].claimable;              // @> rewards of WHOEVER owns id `userId` in the ledger
    portfolio[userId].claimable = 0;
    REWARD_VAULT.pay(to, amount);                               // @> vault sends them to the caller, not the owner
}
```

Because the ledger keys rewards by a bare integer id and trusts the whitelisted gateway's claim about who the caller is, an id minted cheaply in the retired registry collects the pre-sale rewards of the live user holding the same number.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as Balancer
    participant R as Retired registry
    participant G as Claim gateway
    participant L as Ledger / reward vault
    participant P as DAGR/USDT pool
    A->>B: flash loan 350 USDT (7 × 50)
    loop 7 times (ids 619..625)
        A->>R: regUser() → receive the next id
        A->>G: claimAllRewards(nftId)
        G->>R: who is the caller? → id 619..625
        G->>L: pay rewards of that id to the caller
        L-->>A: DAGR of the live user with the same id
    end
    A->>P: sell DAGR for USDT (5% fee returns to vault)
    A->>B: repay 350 USDT — keep 1104.11 USDT
```

## Fix

**Stop the retired registry from handing out new user ids.** The attack begins with a registration in the retired registry, since that is where the attacker receives an id (619, 620, …) that the live registry has already given to another user. The patch makes the two functions of the retired `UserContract` that allocate ids revert with `Registry retired`, and it leaves the storage layout, the interface, the lookups and the per-user functions of the existing users as they are. `registerUser()` is the path the attack uses:

```diff
         string memory name,
         uint256 tokenAmount
     ) external onlyWhitelisted returns (uint256) {
+        // FIX: this registry is retired. Its users were copied to the live registry, which
+        // allocates every new id. An id minted here repeats a number the live registry has
+        // already given to another user, and contracts that still resolve callers through
+        // this registry would treat the newcomer as that user.
+        revert("Registry retired");
         require(newUser != address(0), "Invalid newUser");
         require(bytes(referralCode).length > 0, "Referral code required");
         require(bytes(name).length > 0, "Name required");
```

The same line closes `registerInitialUser()`, the bootstrap path that also runs `userCounter++`:

```diff
         uint256 nftId,
         address newUser
     ) external onlyWhitelisted returns (uint256) {
+        revert("Registry retired"); // FIX: no new ids, see registerUser()
         require(newUser != address(0), "Invalid newUser");
```

**Why it stops the exploit.** `regUser()` on the retired registration contract takes the 50 USDT fee, mints the NFT and then calls `registerUser()` on the registry, which used to run `userCounter++` and return id 619. With the patch that call reverts, so the first of the seven registrations fails and the revert travels up through the flash-loan callback and Balancer, which rolls back the whole transaction including the fee. The claim gateway looks the caller up with `getUserByAddressAndNft()` of this same registry, which means an attacker who cannot register has no id to claim with. In the patched run the owners of ids 619–625 keep their 1,400.945998994836220383 DAGR, the reward vault keeps its 94,079.009673917111680667 DAGR and the attacker ends with 0 USDT.

**What this patch leaves open.** The other half of the bug sits in the claim gateway and the pre-sale ledger, where the gateway resolves callers through the retired registry and the ledger pays a position without comparing the beneficiary with its owner in the live registry. Both are proxies whose implementations are unverified, so they cannot be patched from source and nothing about them is tested here. They deserve a fix of their own, because the trace shows the ledger paying whichever id and beneficiary the gateway passes in. The sketch below shows the intended check against the reconstructed ledger code from the section The call above, and the retired gateway should also be removed from the ledger's whitelist.

```diff
 function claimAllRewards(uint256 userId, address to) external {
     require(whitelisted[msg.sender], "gateway only");
+    // The position must belong to `to` in the LIVE registry. A matching id from
+    // another (retired) registry gives no right to it.
+    require(LIVE_REGISTRY.ownerOf(userId) == to, "not the position owner");
     uint256 amount = portfolio[userId].claimable;
     portfolio[userId].claimable = 0;
     REWARD_VAULT.pay(to, amount);
 }
```

**Provenance.** We found no post-mortem or statement from the project, so the fix is derived from the root cause above. The retired registry and its registration contract are verified on Etherscan and the registry's source reproduces the deployed bytecode, while the claim gateway, the pre-sale ledger, the reward vault and the live registry are proxies with unverified implementations. The patch therefore closes the bug at the verified place where the colliding id is created, which covers every whitelisted registrar and with it `ProxyRegister.regUser()`. The registry is a plain contract without an upgrade path, so going by its verified source the equivalent step on chain is the owner calling `setWhitelistedContract(registration, false)`, after which `registerUser()` fails its `onlyWhitelisted` check.

**Verified with Foundry.** The patched source ([patch/src/contracts/DAGV1/UserContract.sol](patch/src/contracts/DAGV1/UserContract.sol)) is compiled with the on-chain contract's settings (solc 0.8.31, optimizer off) and etched over the retired registry at the fork block ([patch/runtime/](patch/runtime/0x44b06701971637eb4f748ff543472b91fe8c19b1.hex)). [test/DAGrow_patch.sol](test/DAGrow_patch.sol) then runs the Playground exploit ([test/2026-12-DAGrow.sol](test/2026-12-DAGrow.sol)) against both versions.

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-DAGrow_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitTakesOtherUsersRewards` (control, original code) | PASS: rewards owed to ids 619–625 go from 1,400.945998994836220383 DAGR to 0, the vault loses 1,330.898699045094409364 DAGR, the attacker gains 1,104.113374 USDT and the retired registry's `userCounter` moves from 618 to 625 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Registry retired`, each of the seven owners keeps the rewards owed, the vault's DAGR is unchanged, the attacker gains 0 USDT and `userCounter` stays at 618 |
| `test_patched_existingUsersStillServed` (functionality) | PASS: a user registered on the original code reads back unchanged under the patched code, can still rename through the registration contract (fuel 100 → 90), and a newcomer who tries to register is refused and keeps the 50 USDT fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed registry. "Go to the fix" lands on the `revert("Registry retired")` line in `registerUser()`, where the first registration stops.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-DAGrow_exp -vv
```

`testExploit` flash-borrows 350 USDT from Balancer, registers seven times in the retired registry to receive ids 619–625, claims each through the still-whitelisted gateway, sells the DAGR in the DAGR/USDT pool, and asserts the figures match the attack transaction to the wei: rewards taken from the position owners **1,400.945998994836220383 DAGR** (`1,400,945,998,994,836,220,383`), reward-vault loss after the pool's fee **1,330.898699045094409364 DAGR** (`1,330,898,699,045,094,409,364`), pool USDT paid out **1,454.113374** (`1,454,113,374`), and attacker profit **1,104.113374 USDT** (`1,104,113,374`). It also asserts each drained id now has zero claimable left although none of the seven owners took part.
