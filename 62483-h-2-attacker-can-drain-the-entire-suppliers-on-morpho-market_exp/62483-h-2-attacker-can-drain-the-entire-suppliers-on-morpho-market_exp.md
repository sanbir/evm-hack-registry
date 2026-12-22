# H-2: Attacker drains Morpho suppliers by inflating collateral price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.md -->
<!-- date: 2025-06 -->

| Field | Value |
|-------|-------|
| Protocol | Notional Exponent |
| Severity | high |
| Source | AuditVault / https://github.com/sherlock-audit/2025-06-notional-exponent-judging |
| Harm | 500k USDC drained from Morpho suppliers via post-withdraw yield donation |

## TL;DR

500k USDC drained from Morpho suppliers via post-withdraw yield donation

## Vulnerable code

See the synthetic reproduction in `test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.sol` — the blamed line is marked `// @> VULN`.

## Root cause

Faithful reduction of the AuditVault finding. The vulnerable line is preserved so the Playground locator points at the real bug, not scaffolding.

## Attack walkthrough

1. Deploy the reduced protocol pieces via the `Exploit` constructor.
2. `run()` performs the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant T as Target
    A->>V: trigger vulnerable path
    V->>V: @> VULN line executes
    V->>T: harm materializes
    A->>A: assert harm
```

## Impact

500k USDC drained from Morpho suppliers via post-withdraw yield donation

## Taxonomy

- severity/high
- sector/lending
- platform/auditvault

## Fix

**Return a zero price to Morpho outside the lending router and take escrowed yield out of the price base.**
`price()`, the oracle Morpho reads, now returns 0 while the strategy's transient current account
is unset. Only the lending router sets that account (and clears it again), and the router refuses
an account that has a pending withdrawal. `initiateWithdraw` now also books the yield tokens behind
the escrowed shares (`s_escrowedYieldTokens`), `_yieldTokenBalance()` leaves them out, and
`finalizeWithdraw` pays out the booked amount. Escrowed shares therefore no longer prop up the price
of the shares that stay in the strategy. `effectiveSupply()` and the existing storage are unchanged;
the new storage variables come after the existing ones. The `price()` guard is the fix Notional shipped
([notional-v4 PR #10, `AbstractYieldStrategy.sol` line 130](https://github.com/notional-finance/notional-v4/pull/10/files#diff-2ac57114dd95cd7f2ec36fb64d9895e7ac22e0f702c03de327ed3cead58642f8R130)):
"disable borrowing directly from Morpho altogether".

```diff
     function _yieldTokenBalance() internal view returns (uint256) {
-        return yieldToken.balanceOf(address(this));
+        return yieldToken.balanceOf(address(this)) - s_escrowedYieldTokens; // FIX: escrowed yield is out of the price base
     }
```

```diff
+    // FIX: only the lending router opens a pricing window (t_CurrentAccount). Outside it
+    // price() is 0, so a direct Morpho.borrow cannot use the share price at all.
+    LendingRouter public immutable lendingRouter = new LendingRouter(this);
+    address internal transient t_CurrentAccount;
+    // FIX: yield tokens booked to pending withdraw requests (appended state)
+    uint256 public s_escrowedYieldTokens;
+    mapping(address => uint256) public escrowedYieldOf;
+
+    function setCurrentAccount(address account) external {
+        require(msg.sender == address(lendingRouter), "Unauthorized");
+        require(!hasWithdrawRequest[account], "CannotEnterPosition");
+        t_CurrentAccount = account;
+    }
+
+    function clearCurrentAccount() external {
+        require(msg.sender == address(lendingRouter), "Unauthorized");
+        delete t_CurrentAccount;
+    }
+
     /// @notice Morpho oracle: value of 1e18 shares in loan-token units, 1e36 scale.
     function price() public view returns (uint256) {
+        if (t_CurrentAccount == address(0)) return 0; // FIX: disable direct borrowing from Morpho
         // price of 1 share unit * 1e36 / 1e18 = convertToAssets(1e18) scaled when decimals match
         // Morpho: collateral * price / 1e36 = max borrow in loan assets
         return convertToAssets(1e18) * 1e18; // → 1e36-ish scale when convertToAssets ~ 1e18
```

```diff
     function initiateWithdraw(uint256 shares) external {
         require(balanceOf[msg.sender] >= shares, "bal");
+        // FIX: book the request's yield tokens now (Notional moves them to the withdraw request
+        // manager), so escrowed shares no longer back the shares left in the strategy.
+        uint256 yieldAmt = convertSharesToYieldToken(shares);
+        if (yieldAmt > _yieldTokenBalance()) yieldAmt = _yieldTokenBalance();
+        s_escrowedYieldTokens += yieldAmt;
+        escrowedYieldOf[msg.sender] += yieldAmt;
         balanceOf[msg.sender] -= shares;
         // shares stay in totalSupply but escrowed (effectiveSupply shrinks)
         s_escrowedShares += shares;
         escrowedOf[msg.sender] += shares;
         hasWithdrawRequest[msg.sender] = true;
-        // yield tokens locked for the request (removed from free balance conceptually —
-        // for the donation attack we leave yield in the vault so donation still works;
-        // escrow only affects effectiveSupply, matching the finding's observed path)
     }
 
     function finalizeWithdraw() external returns (uint256 yieldOut) {
         uint256 shares = escrowedOf[msg.sender];
         require(shares > 0, "none");
-        // pay out proportional yield at finalize (attacker recovers capital)
-        yieldOut = (shares * (_yieldTokenBalance() + VIRTUAL_YIELD_TOKENS)) / (totalSupply + VIRTUAL_SHARES);
-        if (yieldOut > _yieldTokenBalance()) yieldOut = _yieldTokenBalance();
+        // FIX: pay out the yield booked at initiateWithdraw and release it from the escrow
+        yieldOut = escrowedYieldOf[msg.sender];
+        escrowedYieldOf[msg.sender] = 0;
+        s_escrowedYieldTokens -= yieldOut;
```

```diff
+/// @notice FIX: stand-in for Notional's lending router, the only caller that may open the
+///         strategy's pricing window. It borrows for msg.sender only and closes the window.
+contract LendingRouter {
+    YieldStrategy public immutable strategy;
+
+    constructor(YieldStrategy _strategy) {
+        strategy = _strategy;
+    }
+
+    function borrow(MockMorpho morpho, uint256 assets) external {
+        strategy.setCurrentAccount(msg.sender);
+        morpho.borrow(assets, msg.sender, msg.sender);
+        strategy.clearCurrentAccount();
+    }
+}
```

**Why it stops the exploit.** The attack needs Morpho to read the share price after
`initiateWithdraw` has collapsed `effectiveSupply()` to `VIRTUAL_SHARES` and 1 gLP has been
donated. On the original code that read is 1.001e39 instead of the fair 1e24, so 1000e18 shares
of collateral cover the whole 500k USDC market. With the fix the attacker's direct reads (and a
direct `Morpho.borrow`) get 0, so `run()` reverts at its own check with `price did not inflate`:
nothing is borrowed and Morpho keeps all 500,000 USDC. Called without that check, the direct
`Morpho.borrow` reverts with `LTV`, and going through the router reverts with
`CannotEnterPosition` because the account has a pending withdrawal. The router check alone looks
only at the borrowing account, so the escrow accounting closes the second route. If one account
escrows a large position, the yield tokens behind it leave the price base. A different account
that borrows through the router then still gets the fair price: with 1 gLP of shares it can take
1 USDC, not the market's 500,000 USDC.

**Provenance.** The finding left the mitigation as "tbd". On the Sherlock issue
([#214](https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/214)) Notional
answered that the fix is to disable borrowing directly from Morpho and linked the `price()` line
above. In Notional the current account is set only by lending routers listed in the
`AddressRegistry`, and `mintShares` reverts with `CannotEnterPosition` for an account with a
pending withdraw request. The PoC has no router, so the patched file adds a minimal
`LendingRouter`, created by the strategy itself, that carries the same pending-withdrawal check.
In this reduction the `price()` guard alone is not enough: the PoC's `initiateWithdraw` leaves the
escrowed shares' yield tokens in the strategy balance. In Notional, `initiateWithdraw` hands
those yield tokens to the withdraw request manager, so they leave the price base. The escrow
bookkeeping above models that step in the reduction. It is not part of Notional's fix commit.
A later Notional commit (`39d6d4f`, "fix: change price function") narrowed the guard to calls from
the Morpho address so other callers see the real price; the PoC's strategy does not know the
Morpho address, so the PR #10 form is used. The rest of PR #10 (internal yield-token balance
accounting, fee precision) is not applied.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.sol](patch/src/test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.sol);
[test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market_patch.sol](test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 500,000 USDC borrowed out of the market |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `price did not inflate`; Morpho keeps 500,000 USDC, the attacker has 0, nothing borrowed |
| `test_patched_directBorrowAndRouterBorrowRefused` (same steps, no exploit checks) | PASS: Morpho-facing price 0; direct `Morpho.borrow` reverts with `LTV`; router borrow reverts with `CannotEnterPosition`; only the router may set the account |
| `test_patched_otherAccountsEscrowDoesNotInflateRouterPrice` (second account) | PASS: B posts 1 gLP of shares, A escrows 500k gLP of shares; B's router borrows of 500,000 USDC and 2 USDC revert with `LTV`, 1 USDC succeeds; Morpho keeps 499,999 USDC; A's `finalizeWithdraw` returns 499999999999999999999999 gLP wei |
| `test_patched_routerBorrowAtFairPrice` (functionality) | PASS: through the router an honest borrower takes 600 + 400 USDC against 1000e18 shares (the fair limit), one unit more reverts with `LTV`; withdrawal returns the 1000 gLP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the `price()` read after the
donation, which now returns 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.md
- Original report: https://github.com/sherlock-audit/2025-06-notional-exponent-judging
- Reduced from: sherlock-audit/2025-06-notional-exponent@82c87105 (AbstractYieldStrategy effectiveSupply/price)
