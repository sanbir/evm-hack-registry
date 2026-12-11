// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): turning a coupon period
// freezes bond mints and burns for 3 blocks, the flash-loan protection Plaza shipped
// (BondToken.auctionStartTransfersPause / AuctionRecentlyStarted). Everything else is
// the vulnerable file unchanged, including the Exploit and the attack it runs.
import {Exploit, BondToken, Erc20, Distributor, Pool, FlashBond} from
    "../patch/src/test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou.sol";

// Patch verification for finding 49235 (Plaza H-6, flash-minted bonds claim every coupon).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49235-h-6-malicious-user-can-leverage-flash-loans-to-claim-all-cou_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49235PatchTest is Test {
    uint256 constant COUPONS = 1000 ether;
    uint256 constant VICTIM_BONDS = 100 ether;
    address constant VICTIM = address(0xBEEF);

    /// Same attack, patched BondToken: the flash-minted bonds cannot be burned in the
    /// block that turned the period, so the flash loan cannot be repaid and the whole
    /// transaction (startAuction, distribute and the 1000-coupon claim) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 coupon = e.coupon();
        BondToken bond = e.bond();

        // The burn reverts with AuctionRecentlyStarted; FlashBond surfaces it as "callback".
        vm.expectRevert(bytes("callback"));
        e.run();

        assertEq(coupon.balanceOf(address(e)), 0, "attacker got no coupons");
        assertEq(coupon.balanceOf(address(e.pool())), COUPONS, "pool still holds the 1000 coupons");
        assertEq(coupon.balanceOf(address(e.distributor())), 0, "nothing was distributed");
        assertEq(bond.balanceOf(address(e)), 0, "no flash-minted bonds remain");
        assertEq(bond.balanceOf(VICTIM), VICTIM_BONDS, "holder keeps 100 bonds");
        assertEq(bond.currentPeriod(), 0, "period turn rolled back");
    }

    /// The same deployment still pays an honest holder: the period turns, the coupons are
    /// distributed and the 100-bond holder is paid 100 coupons.
    function test_patched_holderIsPaidAfterAuction() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Distributor dist = e.distributor();

        pool.startAuction();
        pool.distribute();
        uint256 paid = dist.claim(VICTIM);

        assertEq(paid, VICTIM_BONDS, "holder paid one coupon per bond");
        assertEq(e.coupon().balanceOf(VICTIM), VICTIM_BONDS, "holder received 100 coupons");
        assertEq(e.coupon().balanceOf(address(dist)), COUPONS - VICTIM_BONDS, "rest stays in the distributor");
    }

    /// Mints and burns are paused only for the 3 blocks after a period turn, then work again.
    function test_patched_mintBurnPausedOnlyBriefly() public {
        BondToken bond = new BondToken();
        FlashBond flash = new FlashBond(bond);
        bond.mint(address(this), 10 ether); // no period turned yet: allowed
        bond.burn(address(this), 1 ether);
        assertEq(bond.balanceOf(address(this)), 9 ether, "mint and burn work before any auction");

        bond.increaseIndexedAssetPeriod(1e18);
        uint256 turned = block.number;
        assertEq(bond.transfersResumeBlock(), turned + 3, "pause window set");

        vm.expectRevert(bytes("AuctionRecentlyStarted"));
        bond.mint(address(this), 1 ether);
        vm.roll(turned + 2);
        vm.expectRevert(bytes("AuctionRecentlyStarted"));
        bond.burn(address(this), 1 ether);
        // A same-transaction flash loan cannot be taken across the pause either.
        vm.expectRevert(bytes("AuctionRecentlyStarted"));
        flash.loan(address(this), 1 ether, "");

        vm.roll(turned + 3);
        bond.mint(address(this), 1 ether);
        bond.burn(address(this), 2 ether);
        assertEq(bond.balanceOf(address(this)), 8 ether, "mint and burn work again after 3 blocks");
    }
}
