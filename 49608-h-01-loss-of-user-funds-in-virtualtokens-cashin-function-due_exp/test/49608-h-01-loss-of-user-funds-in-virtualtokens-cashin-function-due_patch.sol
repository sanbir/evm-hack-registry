// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VirtualToken.cashIn mints
// `amount` instead of msg.value, as the Code4rena recommendation and the Lambo.win
// sponsor's response ask. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due.sol";

// Patch verification for finding 49608 (Lambo.win VirtualToken.cashIn mints msg.value).
// The control (the deposit is minted 0 shares on the original code) is the PoC's own test,
// test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49608PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched VirtualToken: the 100 USDT deposit is minted 100 shares, so the
    /// exploit's check that it was minted 0 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("minted 0"));
        e.run();

        // The run was rolled back: nothing was deployed, nothing marked as locked.
        assertEq(address(e.token()), address(0), "no token left behind");
        assertEq(address(e.marker()), address(0), "no marker left behind");
        assertEq(vm.computeCreateAddress(address(e), 3).code.length, 0, "marker never deployed");

        // The same steps run() performs (mint 100, approve, cashIn 100 with no ETH), done
        // directly against the patched contracts: the depositor is credited 100 shares.
        Asset asset = new Asset();
        VirtualToken token = new VirtualToken(asset);
        asset.mint(address(this), e.AMOUNT());
        asset.approve(address(token), e.AMOUNT());
        token.cashIn(e.AMOUNT());

        assertEq(token.balanceOf(address(this)), 100 ether, "100 shares for 100 USDT");
        assertEq(asset.balanceOf(address(token)), 100 ether, "100 USDT pulled");
        assertEq(token.lastValue(), 0, "no ETH was sent");
        assertEq(token.minted(), 100 ether, "minted the amount");
        console2.log("patched shares minted for 100 USDT");
        console2.log(token.balanceOf(address(this)));
    }

    /// The patched cashIn credits each depositor exactly what it pulled from them,
    /// across several deposits, and shares stay equal to the backing.
    function test_patched_cashInMintsTheDepositedAmount() public {
        Asset asset = new Asset();
        VirtualToken token = new VirtualToken(asset);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        asset.mint(alice, 70 ether);
        asset.mint(bob, 5 ether);

        vm.startPrank(alice);
        asset.approve(address(token), 70 ether);
        token.cashIn(30 ether);
        token.cashIn(40 ether);
        vm.stopPrank();

        vm.startPrank(bob);
        asset.approve(address(token), 5 ether);
        token.cashIn(5 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(alice), 70 ether, "alice: 30 + 40");
        assertEq(token.balanceOf(bob), 5 ether, "bob: 5");
        assertEq(asset.balanceOf(alice), 0, "alice paid 70");
        assertEq(asset.balanceOf(bob), 0, "bob paid 5");
        assertEq(asset.balanceOf(address(token)), 75 ether, "token backs 75");
        assertEq(token.balanceOf(alice) + token.balanceOf(bob), asset.balanceOf(address(token)), "shares == backing");

        // A deposit with no allowance still reverts in transferFrom; nothing is minted.
        address carol = makeAddr("carol");
        asset.mint(carol, 1 ether);
        vm.prank(carol);
        vm.expectRevert();
        token.cashIn(1 ether);
        assertEq(token.balanceOf(carol), 0, "no allowance, no shares");
    }
}
