// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositETH refreshes sharePrice
// from nETHMinted and its current asset balance at the start of every deposit and every L2
// withdrawal, as Pashov's H-04 recommendation asks. The refreshed index is rounded up so a
// payout can never exceed the backing. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44984-h-04-stale-share-price-usage-leading-to-fund-loss-and-unfair.sol";

// Patch verification for finding 44984 (DepositETH prices withdrawals with a stale sharePrice).
// The control (the withdrawal underpays on the original code) is the PoC's own test,
// test/44984-h-04-stale-share-price-usage-leading-to-fund-loss-and-unfair_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44984PatchTest is Test {
    /// Same run, patched vault: the withdrawal re-prices the shares against the 150 ETH
    /// backing, so the run's check that the price was never refreshed fails and the whole
    /// run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        DepositETH vault = e.vault();

        vm.expectRevert(bytes("price never refreshed"));
        e.run();

        // Rolled back: no 100-for-150 withdrawal happened, nothing is stuck in the vault.
        assertEq(e.paid(), 0, "no underpaid withdrawal recorded");
        assertEq(e.stuck(), 0, "no yield recorded as stuck");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");
        assertEq(asset.balanceOf(address(e)), 150 ether, "depositor keeps its 150");

        // The same sequence on a fresh patched vault: the withdrawal pays the yield.
        Asset a = new Asset();
        DepositETH v = new DepositETH(a);
        a.mint(address(this), 150 ether);
        a.approve(address(v), type(uint256).max);
        v.deposit(address(this), 100 ether);
        assertEq(v.shares(address(this)), 100 ether, "100 shares at 1:1");
        v.pokeYield(50 ether);

        uint256 beforeBal = a.balanceOf(address(this));
        v.messageReceivedL2(3, address(this), v.shares(address(this)));
        uint256 paid = a.balanceOf(address(this)) - beforeBal;
        console2.log("patched sharePrice", v.sharePrice());
        console2.log("patched payout", paid);
        console2.log("left in vault", a.balanceOf(address(v)));

        assertLt(v.sharePrice(), 1 ether, "price refreshed below 1:1");
        assertGt(paid, 150 ether - 1000, "withdrawer gets the 50 of yield");
        assertLe(paid, 150 ether, "never more than the backing");
        assertLt(a.balanceOf(address(v)), 1000, "only rounding dust left");
        assertEq(v.shares(address(this)), 0, "shares burned");
    }

    /// Honest flow: a later depositor is priced against the yield already earned, and both
    /// depositors can exit in full; the last withdrawal does not revert on rounding.
    function test_patched_depositAfterYieldIsFairAndEveryoneExits() public {
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        Asset a = new Asset();
        DepositETH v = new DepositETH(a);
        a.mint(alice, 100 ether);
        a.mint(bob, 150 ether);
        a.mint(address(this), 50 ether);
        vm.prank(alice);
        a.approve(address(v), type(uint256).max);
        vm.prank(bob);
        a.approve(address(v), type(uint256).max);
        a.approve(address(v), type(uint256).max);

        vm.prank(alice);
        v.deposit(alice, 100 ether);
        assertEq(v.shares(alice), 100 ether, "first deposit at 1:1");

        v.pokeYield(50 ether); // the backing is now 150 for 100 shares

        vm.prank(bob);
        v.deposit(bob, 150 ether);
        // Bob pays 150 into a vault worth 1.5 per share: about 100 shares, not 150.
        assertApproxEqAbs(v.shares(bob), 100 ether, 1000, "bob priced with the yield counted");
        assertEq(a.balanceOf(address(v)), 300 ether, "vault holds 300");

        v.messageReceivedL2(3, alice, v.shares(alice));
        v.messageReceivedL2(3, bob, v.shares(bob));

        console2.log("alice out", a.balanceOf(alice));
        console2.log("bob out", a.balanceOf(bob));
        assertApproxEqAbs(a.balanceOf(alice), 150 ether, 1000, "alice: 100 + all 50 of yield");
        assertApproxEqAbs(a.balanceOf(bob), 150 ether, 1000, "bob: his 150 back");
        assertLt(a.balanceOf(address(v)), 1000, "only rounding dust left");
        assertEq(v.nETHMinted(), 0, "all shares burned");
    }
}
