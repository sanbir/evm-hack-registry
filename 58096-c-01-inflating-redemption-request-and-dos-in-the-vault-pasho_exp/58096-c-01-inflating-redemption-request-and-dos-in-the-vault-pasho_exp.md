# Astrolab redemption queues the same shares once per operator and pays the other holder 0

> **Vulnerability classes:** vuln/logic/redemption-accounting · vuln/dos/share-price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob is paid 0 instead of 50 assets. His 100 shares stay in the vault because totalRedemption is 300 and the vault holds 200 |
| **Vulnerable contract** | `Vault.requestRedeem` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | requestRedeem adds the owner's shares again for each new operator |

```mermaid
flowchart TD
    A["Alice and Bob each hold 100 shares and the vault holds 200 assets"] --> B["Alice calls requestRedeem three times with three operators"]
    B --> C["VULN totalRedemption becomes 300"]
    C --> D["Bob's withdraw sees 300 greater than 200 and pays 0"]
    B --> E["Control rejects the second request"]
    E --> F["One queue of 100 leaves 100 assets and Bob is paid 50"]
```

## TL;DR

`requestRedeem` checks that the caller owns the shares. It does not check that this owner already has a request, and the operator address is chosen by the caller. Each call adds `shares` to `totalRedemption`.

Alice holds 100 shares and Bob holds 100. The vault holds 200 assets. Alice queues 100 shares three times. `totalRedemption` is 300. Bob's withdraw compares 200 assets with 300 queued and pays 0. His 100 shares stay.

The fixed request stores one queue per owner. The second call reverts. `totalRedemption` stays 100, 100 assets remain accounted, and Bob's 100 shares are paid 50.

## The vulnerable code

```solidity
if (owner != msg.sender || shares == 0 || balanceOf(owner) < shares) revert Unauthorized();
totalRedemption += shares; // @> VULN: the same shares are added again for a new operator
requested[operator] = shares;
```

The quoted `requestRedeem` uses that owner check and then the redemption total is increased. `totalAccountedAssets` subtracts the inflated total from `totalAssets`.

## Impact

Bob is paid 0 instead of 50 assets. His 100 shares remain because the accounted-asset subtraction does not fit in the vault balance.

## Fix

**Keep one redemption request per owner, so a repeat request replaces the old one.**
`requestRedeem` now stores the request under `owner` instead of the caller-chosen `operator`,
and takes the owner's previous request out of `totalRedemption` before adding the new one. The
function signature, the storage layout and `withdraw` are unchanged. This is the core of the fix
Astrolab shipped ([As4626.sol at f34c311](https://github.com/AstrolabDAO/strats/blob/f34c311f3c5fe6adac4522a9f2a9ead75b8d639a/src/abstract/As4626.sol#L580-L616)).

```diff
-    // Quoted requestRedeem. operator is not checked, and a second call is accepted.
+    // Patched requestRedeem. The request is keyed by owner, as in Astrolab's fix (req.byOwner).
     function requestRedeem(uint256 shares, address operator, address owner) public {
         if (owner != msg.sender || shares == 0 || balanceOf(owner) < shares) revert Unauthorized();
-        totalRedemption += shares; // @> VULN: the same shares are added again for a new operator
-        requested[operator] = shares;
+        totalRedemption = totalRedemption - requested[owner] + shares; // FIX: a repeat request replaces the owner's previous one
+        requested[owner] = shares; // FIX: one request per owner, whatever operator the caller names
     }
```

**Why it stops the exploit.** The attack queues Alice's 100 shares three times, each time under a
new operator, to push `totalRedemption` to 300 against 200 assets. With the fix all three requests
land in Alice's own slot: each one subtracts her previous 100 and adds 100, so the queue stays at
100. The exploit's `require(vault.totalRedemption() == 300 ether, "inflated")` fails and the run
reverts. Replayed step by step on the patched vault, the same three requests leave 100 queued,
and Bob's withdraw of 100 shares pays him 50 and burns his shares.

**Provenance.** Pashov's report gives `f34c311` as the fixes-review commit. In it Astrolab moved
requests from `req.byOperator[operator]` to `req.byOwner[_owner]`; a repeat request subtracts the
old `request.shares` from `req.totalRedemption` and adds the new amount. The same commit also
requires `_operator == msg.sender` (or an allowance from the owner) and rejects a re-request lower
than the pending one, which it needs for its request price average. This model has no allowances
and no request price, so the patch adopts only the per-owner keying and the replace-on-repeat
accounting, which remove the root cause. The `VaultFixed` contract used by the PoC's control test
rejects the second request instead (`"pending"`); the patched `Vault` follows Astrolab's shipped
behaviour and replaces it. The `operator` parameter stays in the signature but is no longer used.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho.sol](patch/src/test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho.sol);
[test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho_patch.sol](test/58096-c-01-inflating-redemption-request-and-dos-in-the-vault-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_three_requests_pay_bob_nothing` (control, original code) | PASS: `totalRedemption` 300 against 200 assets, Bob paid 0, his 100 shares stay |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated`; the same three requests leave `totalRedemption` at 100 and Bob is paid 50 |
| `test_patched_requestsPerOwnerStillWork` (functionality) | PASS: an owner's re-request replaces the pending one (40, then 100, then 60), two owners' requests add up to 80, a non-owner is rejected, and a 100-share withdraw pays 60 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on Alice's second request, where
`totalRedemption` stays at 100.
