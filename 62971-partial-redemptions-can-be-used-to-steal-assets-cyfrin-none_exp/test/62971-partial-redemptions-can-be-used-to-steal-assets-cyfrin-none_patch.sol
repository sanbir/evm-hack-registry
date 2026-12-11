// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on a partial fill,
// AccountableAsyncRedeemVault._reduce() now also subtracts the filled value
// (shares * request.sharePrice / precision) from request.totalValue, as Cyfrin
// recommended. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the redemption sequence it runs.
import "../patch/src/test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none.sol";

// Patch verification for finding 62971 (partial redemptions inflate the averaged
// request.sharePrice). The control (the theft succeeds on the original code) is the
// PoC's own test, test/62971-partial-redemptions-can-be-used-to-steal-assets-cyfrin-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract PartialRedemptionPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant PRECISION = 1e18;
    uint256 internal constant PRICE = 2 * 1e18;
    uint256 internal constant SHARES = 100 ether;
    uint256 internal constant PARTIAL = 50 ether;
    uint256 internal constant POOL = 1_000_000 ether;
    uint256 internal constant FAIR = 400 ether; // 200 shares at price 2

    /// Same attack, patched vault: the re-request averages against the true remaining
    /// value, the controller is credited exactly the fair 400, so the exploit's
    /// "credited more than fair" check reverts and nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("no over-credit"));
        e.run();
        assertEq(e.stolenAssets(), 0, "run rolled back: nothing stolen");
        assertEq(e.vaultAddr(), address(0), "run rolled back: nothing deployed");

        // Replay the exact same sequence (request 100 @2, fill 50, re-request 100 @2,
        // fill the rest) against the patched vault and check the pool directly.
        MiniToken asset = new MiniToken("Stolen Base Asset", "STOLEN-ASSET");
        AccountableAsyncRedeemVault vault =
            new AccountableAsyncRedeemVault(address(asset), PRECISION, ProcessingMode.RequestPrice);
        asset.mint(address(vault), POOL);

        vault.requestRedeem(address(this), SHARES, PRICE);
        vault.fulfillRedeemRequest(address(this), PARTIAL);
        (uint256 s, uint256 tv, uint256 sp) = vault.requestOf(address(this));
        assertEq(s, 50 ether, "50 shares left");
        assertEq(tv, 100 ether, "totalValue reduced by the 100 already credited");
        assertEq(sp, PRICE, "price unchanged");

        vault.requestRedeem(address(this), SHARES, PRICE);
        (s, tv, sp) = vault.requestOf(address(this));
        assertEq(s, 150 ether, "150 shares queued");
        assertEq(tv, 300 ether, "totalValue = 150 shares at price 2");
        assertEq(sp, PRICE, "averaged price stays 2 (was 2.666... on the original code)");

        vault.fulfillRedeemRequest(address(this), s);
        uint256 credited = vault.maxWithdraw(address(this));
        assertEq(credited, FAIR, "credited exactly the fair 400 (original code: ~500)");
        console2.log("patched credited (wei)", credited);

        // No surplus exists: even 1 wei beyond fair cannot be withdrawn.
        vm.expectRevert(bytes("exceeds maxWithdraw"));
        vault.withdraw(ATTACKER, credited + 1);
        assertEq(asset.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(asset.balanceOf(address(vault)), POOL, "pool intact");
    }

    /// Honest redemptions still work: partial fills, re-requests at a different price
    /// average correctly, VaultPrice mode is unaffected, and withdraw pays out.
    function test_patched_partialFillsAndReRequestsPayFairValue() public {
        MiniToken asset = new MiniToken("Base Asset", "ASSET");
        AccountableAsyncRedeemVault vault =
            new AccountableAsyncRedeemVault(address(asset), PRECISION, ProcessingMode.RequestPrice);
        asset.mint(address(vault), POOL);
        address user = address(0xBEEF);

        // 100 @2, fill 50 (credits 100), re-request 50 @4: remaining value 100 + 200 = 300
        // over 100 shares, average price 3; fill all 100 (credits 300). Fair total:
        // 50*2 + 50*2 + 50*4 = 400.
        vault.requestRedeem(user, SHARES, PRICE);
        vault.fulfillRedeemRequest(user, PARTIAL);
        assertEq(vault.maxWithdraw(user), 100 ether, "first partial fill");
        vault.requestRedeem(user, 50 ether, 4e18);
        (uint256 s, uint256 tv, uint256 sp) = vault.requestOf(user);
        assertEq(s, 100 ether, "shares");
        assertEq(tv, 300 ether, "remaining 100 + new 200");
        assertEq(sp, 3e18, "average price 3");

        // Fill in two steps to exercise a second partial fill.
        vault.fulfillRedeemRequest(user, 40 ether);
        (s, tv,) = vault.requestOf(user);
        assertEq(s, 60 ether, "60 left");
        assertEq(tv, 180 ether, "60 shares at price 3");
        vault.fulfillRedeemRequest(user, 60 ether);
        assertEq(vault.maxWithdraw(user), 400 ether, "fair 400 in total");
        assertEq(vault.totalQueuedShares(), 0, "queue empty");
        (s, tv, sp) = vault.requestOf(user);
        assertEq(s + tv + sp, 0, "request deleted after the full fill");

        vm.prank(user);
        vault.withdraw(user, 400 ether);
        assertEq(asset.balanceOf(user), 400 ether, "user paid");
        assertEq(asset.balanceOf(address(vault)), POOL - 400 ether, "pool paid exactly 400");

        // VaultPrice mode keeps totalValue at 0; a partial fill still works.
        AccountableAsyncRedeemVault v2 =
            new AccountableAsyncRedeemVault(address(asset), PRECISION, ProcessingMode.VaultPrice);
        v2.requestRedeem(user, SHARES, PRICE);
        v2.fulfillRedeemRequest(user, PARTIAL);
        (s, tv,) = v2.requestOf(user);
        assertEq(s, 50 ether, "VaultPrice: partial fill reduces shares");
        assertEq(tv, 0, "VaultPrice: totalValue untouched");
    }
}
