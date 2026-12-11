# TrustSwap LockToken: withdrawTokens transfers before clearing nftMinted

> **Vulnerability classes:** vuln/reentrancy/single-function
>
> **Reproduction:** faithful local reproduction of AuditVault 57521. `withdrawTokens` calls `token.transfer` and `nft.burn` before `nftMinted[id] = false`. A token callback re-enters the same id and pulls the deposit a second time.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown.md -->
<!-- date: 2022-08 -->

## Root cause

Zokyo's TrustSwap review of `LockToken.withdrawTokens` reports external `transfer` and `burn` calls before `nftMinted[id]` is written false. While the flag is still true, the same id can be withdrawn again.

```solidity
uint256 amount = depositOf[id];
// @> VULN: external transfer and burn run before nftMinted[id] is cleared
token.transfer(msg.sender, amount);
nft.burn(id);
nftMinted[id] = false;
```

## Attack path

```mermaid
flowchart TD
    A["Attacker and victim each lock 1000 LOCK"] --> B["Pool holds 2000 LOCK and both ids are minted"]
    B --> C["Attacker calls withdrawTokens on their id"]
    C --> D["token.transfer runs while nftMinted is still true"]
    D --> E["Callback reenters withdrawTokens for the same id"]
    E --> F["Second transfer pulls the victim lock"]
    F --> G["Sink receives the stolen 1000 LOCK"]
```

## Impact

The attacker deposited 1,000 LOCK and finished with that principal back. The other locker's 1,000 LOCK was transferred as well and forwarded to the sink. A fixed `withdrawTokens` clears `nftMinted` before the external calls, the reentered withdraw reverts, and the victim lock stays intact.

## Fix

**Guard lockTokens and withdrawTokens with nonReentrant and clear nftMinted before the transfer.**
`LockToken` gets a `nonReentrant` modifier backed by a `_notEntered` flag, appended after the last
state variable and set in the constructor. `lockTokens` and `withdrawTokens` use it, and
`withdrawTokens` writes `nftMinted[id] = false` before `token.transfer` and `nft.burn`. The existing
state variables keep their slots and the external interface is unchanged.

```diff
     mapping(uint256 => bool) public nftMinted;
+    bool private _notEntered; // FIX: reentrancy lock (appended after the last state variable)
 
+    // FIX: the guard Team Finance's LockToken uses on lockToken and withdrawTokens
+    modifier nonReentrant() {
+        require(_notEntered, "ReentrancyGuard: reentrant call");
+        _notEntered = false;
+        _;
+        _notEntered = true;
+    }
+
     constructor(HookToken _token, NftBurn _nft) {
         token = _token;
         nft = _nft;
+        _notEntered = true; // FIX
     }
 
-    function lockTokens(uint256 amount) external returns (uint256 id) {
+    function lockTokens(uint256 amount) external nonReentrant returns (uint256 id) {
 ...
-    function withdrawTokens(uint256 id) external {
+    function withdrawTokens(uint256 id) external nonReentrant {
         require(nftMinted[id], "not minted");
         require(ownerOf[id] == msg.sender, "not owner");
         uint256 amount = depositOf[id];
-        // @> VULN: external transfer and burn run before nftMinted[id] is cleared
+        nftMinted[id] = false; // FIX: clear the flag before the external transfer and burn
         token.transfer(msg.sender, amount);
         nft.burn(id);
-        nftMinted[id] = false;
     }
```

**Why it stops the exploit.** The attack relies on `token.transfer` calling back into the attacker
while the outer `withdrawTokens` has not yet closed the lock, so the same id pays out twice. With
the fix the outer call holds the reentrancy lock, and the lock's `nftMinted` flag is already false
when the transfer runs. The reentered `withdrawTokens` fails with
`ReentrancyGuard: reentrant call`. The exploit's `try/catch` swallows that, and the outer withdraw
pays the attacker its own 1,000 LOCK only. `stolen` is 0, the run's `require(stolen == PRINCIPAL)`
reverts with `stolen`, and the sink receives 0 LOCK. Replaying the steps without that final check,
the pool keeps the victim's 1,000 LOCK and the victim's lock stays open.

**Provenance.** Zokyo recommended OpenZeppelin's `nonReentrant` modifier for `withdrawTokens`,
`migrate`, `lockNFTs` and `lockTokens`; the re-audit marks the finding resolved. TrustSwap's Team
Finance `LockToken` (Solidity 0.6.2, like the audited code) as verified on Etherscan
([0x48d118c9…](https://etherscan.io/address/0x48d118c9185e4dbafe7f3813f8f29ec8a6248359#code), the
implementation in use at the October 2022 Team Finance exploit) has a `_notEntered`-based `nonReentrant` modifier on
`lockToken` and `withdrawTokens`, and sets `nftMinted[_id] = false` before the burn and the token
transfer. The patch applies those two parts to this PoC's simplified `LockToken`. `migrate` and
`lockNFTs` do not exist in the model. The real contract sets `_notEntered` in `initialize()`
(it sits behind a proxy); the model has no proxy, so the constructor sets it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown.sol](patch/src/test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown.sol);
[test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown_patch.sol](test/57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reenter_withdraw_drains_other_lock` (control, original code) | PASS: 1,000 LOCK stolen to the sink, pool drained from 2,000 to 0, attacker keeps its own 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stolen`, sink gets 0; replayed steps: reentry refused with `ReentrancyGuard: reentrant call`, attacker gets 1,000, pool keeps the victim's 1,000, victim lock still open |
| `test_patched_lockAndWithdrawStillWork` (functionality) | PASS: two locks (500 and 700 LOCK), withdraw returns 500 and burns the lock NFT once, the other lock stays, a second withdraw of the same id reverts with `not minted`, the next lock gets id 3 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LockToken`. "Go to the fix" stops on the guard that refuses the
reentered `withdrawTokens`.

## PoC

```bash
cd 57521-reentrancy-in-main-functions-zokyo-none-trustswap-markdown_exp
forge test -vv
```

## Sources

- AuditVault finding 57521
- Zokyo, TrustSwap, 2022-08-08: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-08-TrustSwap.md
