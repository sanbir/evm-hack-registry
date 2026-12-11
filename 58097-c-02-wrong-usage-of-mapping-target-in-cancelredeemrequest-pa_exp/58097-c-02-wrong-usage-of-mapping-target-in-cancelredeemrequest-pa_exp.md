# Astrolab: `cancelRedeemRequest` burns another user's shares

> **Vulnerability classes:** vuln/access-control · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `cancelRedeemRequest` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles (ERC20 share ledger, `sharePrice()` NAV read, `requestRedeem` escrow, `AsMaths.mulDiv`); local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md -->

## Root cause

The `cancelRedeemRequest` guard only checks that `msg.sender` is the `operator` or the `owner` — never that the operator holds an allowance over the owner's shares — and it reads the redeem request from `req.byOperator[operator]` (the *caller's own* request) instead of `req.byOperator[owner]`. So any caller can supply their own request's `shares` and stale `sharePrice`, then have the opportunity-cost burn destroy an arbitrary `owner`'s shares. The vulnerable lines, reproduced verbatim:

```solidity
    function cancelRedeemRequest(
        address operator,
        address owner
    ) external nonReentrant {

        if (owner != msg.sender && operator != msg.sender)
            revert Unauthorized();

@>      Erc7540Request storage request = req.byOperator[operator];
        uint256 shares = request.shares;

        if (shares == 0) revert AmountTooLow(0);

        last.sharePrice = sharePrice();

        if (last.sharePrice > request.sharePrice) {
            // burn the excess shares from the loss incurred while not farming
            // with the idle funds (opportunity cost)
            uint256 opportunityCost = shares.mulDiv(
                last.sharePrice - request.sharePrice,
                weiPerShare
            ); // eg. 1e8+1e8-1e8 = 1e8
            _burn(owner, opportunityCost);
        }
```

## Why it's exploitable here

Following the finding's worked example with `weiPerShare = 1e18`:

1. The attacker holds 1000 shares and opens their own redeem request while `sharePrice()` is `1.5`, storing `req.byOperator[attacker] = {shares: 1000, sharePrice: 1.5}`.
2. Time passes; the strategy's NAV rises and `sharePrice()` becomes `2.0`.
3. The attacker calls `cancelRedeemRequest(operator=attacker, owner=victim)`. `msg.sender == operator` passes the guard, and no allowance over the victim is required or held.
4. `request` is the attacker's own `{1000, 1.5}`. Since `last.sharePrice` (2.0) > `request.sharePrice` (1.5), `opportunityCost = 1000 * (2.0 - 1.5) / 1 = 500` shares, burned from the victim via `_burn(owner, 500)`.
5. The victim loses 500 shares. The attacker needed no allowance and gains nothing but destroys another user's value permissionlessly.

## Attack path

```mermaid
flowchart TD
  S0["Loss marker token deployed"]
  S1["Vault reports share price"]
  S2["Attacker opens own redeem request"]
  S3["Attacker cancels against the victim"]
  S4["Weak auth guard passes"]
  H["Victim's 500 shares burned with no allowance"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L50** — Loss marker token deployed: Setup: a LOSS marker token is minted 1:1 with every destroyed victim share, so the Playground can measure the silent burn.
2. **L132** — Vault reports share price: Setup: sharePrice() returns the vault's NAV per share, injected at the finding's two worked points — 1.5, then later 2.0.
3. **L149** — Attacker opens own redeem request: The attacker requests to redeem 1000 shares at price 1.5, recorded under req.byOperator[attacker] — their own request, priming the misread.
4. **L164** — Attacker cancels against the victim: The attacker calls cancelRedeemRequest(operator=attacker, owner=victim) once NAV has risen to 2.0, targeting shares they never owned.
5. **L171** — Weak auth guard passes: The guard only reverts if the caller is neither operator nor owner; msg.sender is the operator, so it passes with no allowance check.
6. **L173** — Reads caller's own request: Root cause: the request is read from req.byOperator[operator] — the caller's own request — instead of [owner], and no allowance is checked.
7. **L200** — Opportunity-cost burn hits victim: Using the attacker's shares and stale 1.5 price, the opportunity-cost burn of 500 shares is applied to the victim via _burn(owner).
8. **L213** — Victim shares destroyed permissionlessly: victimBurned records 500 of the victim's shares destroyed with zero allowance — anyone can burn another user's tokens for free.

## Fix

**Key redeem requests by owner and require the operator to be the caller with the owner's allowance.** `cancelRedeemRequest` now loads `req.byOwner[owner]`, the owner's own request, instead of the caller's, and both it and `requestRedeem` require `msg.sender` to be the operator and, when acting for another owner, an allowance covering the shares. The vault double gets a minimal ERC20 `allowance` mapping (appended after the last state variable) and `approve`; the existing storage layout and every existing function signature are unchanged. This is the fix Astrolab shipped in its fix-review commit [f34c311](https://github.com/AstrolabDAO/strats/blob/f34c311f3c5fe6adac4522a9f2a9ead75b8d639a/src/abstract/As4626.sol#L580-L681).

```diff
     struct Requests {
-        mapping(address => Erc7540Request) byOperator;
+        mapping(address => Erc7540Request) byOwner; // FIX: requests are keyed by owner
     }
     ...
     function requestRedeem(uint256 shares, address operator, address owner) external nonReentrant {
+        if (operator != msg.sender || (owner != msg.sender && allowance[owner][operator] < shares))
+            revert Errors.Unauthorized(); // FIX: the caller is the operator; acting for another owner needs their allowance
         if (shares == 0) revert Errors.AmountTooLow(0);
         _transfer(owner, address(this), shares); // escrow owner's shares
-        Erc7540Request storage request = req.byOperator[operator];
+        Erc7540Request storage request = req.byOwner[owner]; // FIX: record the request under the owner
         request.shares = shares;
         request.sharePrice = sharePrice();
     }
     ...
     ) external nonReentrant {
 
-        if (owner != msg.sender && operator != msg.sender)
-            revert Errors.Unauthorized();
-
-        Erc7540Request storage request = req.byOperator[operator]; // @> VULN: reads caller's own request (should be req.byOperator[owner]); no allowance check → burns victim's shares below
+        Erc7540Request storage request = req.byOwner[owner]; // FIX: the owner's own request, not the caller's
         uint256 shares = request.shares;
 
+        if (operator != msg.sender || (owner != msg.sender && allowance[owner][operator] < shares))
+            revert Errors.Unauthorized(); // FIX: the caller is the operator; acting for another owner needs their allowance
+
         if (shares == 0) revert Errors.AmountTooLow(0);
     ...
+    // FIX: the ERC20 share allowance read by the operator checks above (the real As4626
+    // is an ERC20 with `allowance`/`approve`). Appended last: the storage layout is unchanged.
+    mapping(address => mapping(address => uint256)) public allowance;
+
+    function approve(address spender, uint256 amount) external returns (bool) {
+        allowance[msg.sender][spender] = amount;
+        return true;
+    }
```

**Why it stops the exploit.** The attack sizes the burn with the attacker's own request (1000 shares at 1.5) and applies it to the victim through `_burn(owner, …)`. With the fix, `cancelRedeemRequest(attacker, victim)` reads `req.byOwner[victim]`; the victim never opened a request, so `shares` is 0 and the call reverts with `AmountTooLow(0)` before any burn. `run()` is rolled back: the victim keeps all 1000 shares and no LOSS is minted. If the victim did have an open request, the operator check reverts with `Unauthorized`, because the attacker holds no allowance over the victim's shares.

**Provenance.** Pashov's report lists Astrolab's fixes-review commit `f34c311`. In it `req.byOperator` becomes `req.byOwner`, `requestRedeem` and `cancelRedeemRequest` key the request by `_owner`, and both start with `if (_operator != msg.sender || (_owner != msg.sender && allowance(_owner, _operator) < shares)) revert Unauthorized();`, which is also the report's recommendation. The patch applies those three changes to the PoC's vault double. Because the double had no ERC20 allowance, it adds the `allowance` mapping and `approve` that the check reads. Two parts of the commit are left out because they do not touch this bug: the allowance decrement after an operator-triggered burn, and the request VWAP/timestamp bookkeeping.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa.sol](patch/src/test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa.sol); [test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa_patch.sol](test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancelRedeem_burnsVictimShares` (control, original code) | PASS: 500 of the victim's shares burned, attacker allowance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AmountTooLow(0)`; the victim keeps 1000 shares, no LOSS minted |
| `test_patched_strangerCannotCancelVictimRequest` (allowance check) | PASS: with the victim's own 400-share request open, a stranger's cancel and request revert with `Unauthorized` |
| `test_patched_ownerCancelBurnsOwnOpportunityCost` (owner flow) | PASS: the owner's cancel burns their own 200-share opportunity cost; a second cancel reverts |
| `test_patched_approvedOperatorActsForOwner` (operator flow) | PASS: an operator approved for 400 shares requests and cancels for the owner |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" shows the request now read from `req.byOwner[owner]`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **attacker opens a 1000-share redeem request at price 1.5, NAV rises to 2.0, then `cancelRedeemRequest` burns 500 of the victim's shares with zero allowance**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
