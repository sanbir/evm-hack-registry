// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.update margins the
// worst-case size of the account (the larger of the settled size, the pending size and the
// new size), as Perennial did in PR 565 (`_worstCasePendingLocal`). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, DSU, Market, Actor} from
    "../patch/src/test/45977-h-2-invariantlib-uses-current-position-for-margin-check-allo.sol";

// Patch verification for finding 45977 (Perennial V2 InvariantLib margin check, H-2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45977-h-2-invariantlib-uses-current-position-for-margin-check-allo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45977PatchTest is Test {
    function _position(Market market, address account)
        internal
        view
        returns (uint256 latest, uint256 current, uint256 collateral, bool pending)
    {
        (latest, current, collateral, pending) = market.positions(account);
    }

    /// Same attack, patched Market: cutting 10 to 5 while withdrawing 95 is margined on the
    /// settled size of 10 (90 / 10,000 = 0.9% < 1.2%), so the update reverts and the
    /// liquidator never gets an account to liquidate.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DSU dsu = e.dsu();
        Market market = e.market();
        Actor user = e.user();

        // 1) The PoC's run() as is: the user's update reverts ("margin" inside the Actor -> "actor").
        vm.expectRevert(bytes("actor"));
        e.run();
        assertEq(dsu.balanceOf(address(e)), 0, "liquidator paid nothing");
        assertEq(e.reward(), 0, "no reward");

        // 2) The same steps one by one, to check the user's state after the blocked update.
        dsu.mint(address(user), 200 ether);
        user.approve(dsu, address(market), 200 ether);
        user.call(address(market), abi.encodeWithSignature("openSettled(uint256,uint256)", 10 ether, 200 ether));

        vm.expectRevert(bytes("actor"));
        user.call(address(market), abi.encodeWithSignature("update(uint256,int256)", 5 ether, -int256(95 ether)));

        (uint256 latest, uint256 current, uint256 collateral, bool pending) = _position(market, address(user));
        assertEq(latest, 10 ether, "settled size");
        assertEq(current, 10 ether, "no pending cut");
        assertEq(collateral, 200 ether, "collateral intact");
        assertFalse(pending, "nothing pending");
        assertEq(dsu.balanceOf(address(market)), 200 ether, "200 DSU still in the market");
        assertEq(dsu.balanceOf(address(user)), 0, "no 95 withdrawal");

        // 200 / 10,000 = 2% is above maintenance: nothing to liquidate.
        vm.expectRevert(bytes("healthy"));
        market.liquidate(address(user));
        assertEq(dsu.balanceOf(address(this)), 0, "no liquidation reward");
    }

    /// An honest cut from 10 to 5 still works: the user may withdraw what keeps the settled
    /// size of 10 at the 1.2% margin (200 - 15 fee - 65 = 120 = 1.2% of 10,000), the pending
    /// size is stored, and the account is not liquidatable. One DSU more is rejected.
    function test_patched_reduceAndWithdrawWithinSettledMargin() public {
        DSU dsu = new DSU();
        Market market = new Market(dsu);
        Actor user = new Actor();
        dsu.mint(address(user), 200 ether);
        user.approve(dsu, address(market), 200 ether);
        user.call(address(market), abi.encodeWithSignature("openSettled(uint256,uint256)", 10 ether, 200 ether));

        vm.expectRevert(bytes("actor"));
        user.call(address(market), abi.encodeWithSignature("update(uint256,int256)", 5 ether, -int256(66 ether)));

        user.call(address(market), abi.encodeWithSignature("update(uint256,int256)", 5 ether, -int256(65 ether)));
        (uint256 latest, uint256 current, uint256 collateral, bool pending) = _position(market, address(user));
        assertEq(latest, 10 ether, "settled size");
        assertEq(current, 5 ether, "pending cut stored");
        assertEq(collateral, 120 ether, "200 - 15 fee - 65");
        assertTrue(pending, "pending");
        assertEq(dsu.balanceOf(address(user)), 65 ether, "withdrawal paid");

        vm.expectRevert(bytes("healthy"));
        market.liquidate(address(user));
    }

    /// Increasing the size is margined on the new, larger size as before:
    /// 10 -> 15 costs a 15 fee, 185 / 15,000 = 1.23% passes; 10 -> 16 (fee 18, 182 / 16,000) does not.
    function test_patched_increaseMarginsNewSize() public {
        DSU dsu = new DSU();
        Market market = new Market(dsu);
        Actor user = new Actor();
        dsu.mint(address(user), 200 ether);
        user.approve(dsu, address(market), 200 ether);
        user.call(address(market), abi.encodeWithSignature("openSettled(uint256,uint256)", 10 ether, 200 ether));

        vm.expectRevert(bytes("actor"));
        user.call(address(market), abi.encodeWithSignature("update(uint256,int256)", 16 ether, int256(0)));

        user.call(address(market), abi.encodeWithSignature("update(uint256,int256)", 15 ether, int256(0)));
        (uint256 latest, uint256 current, uint256 collateral, bool pending) = _position(market, address(user));
        assertEq(latest, 10 ether, "settled size");
        assertEq(current, 15 ether, "pending increase stored");
        assertEq(collateral, 185 ether, "200 - 15 fee");
        assertTrue(pending, "pending");
    }
}
