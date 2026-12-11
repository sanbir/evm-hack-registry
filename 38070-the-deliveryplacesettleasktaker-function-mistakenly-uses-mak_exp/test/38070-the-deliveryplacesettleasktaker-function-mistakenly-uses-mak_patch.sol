// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DeliveryPlace.settleAskTaker
// credits the PointToken-type balance under marketPlaceInfo_.tokenAddress (the token
// tillIn pulls in) instead of makerInfo.tokenAddress, as the finding recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/38070-the-deliveryplacesettleasktaker-function-mistakenly-uses-mak.sol";

// Patch verification for finding 38070 (settleAskTaker credits the wrong token).
// The control (the wrong-token credit happens on the original code) is the PoC's own
// test, test/38070-the-deliveryplacesettleasktaker-function-mistakenly-uses-mak_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38070PatchTest is Test {
    uint8 internal constant POINT = uint8(TokenManager.TokenBalanceType.PointToken);

    /// Same run, patched DeliveryPlace: the credit lands under the point token, so the
    /// exploit's check that the correct-token credit is still zero fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TokenManager tm = e.tokenManager();
        address buyer = e.buyer();
        address pointToken = address(e.pointToken());
        address makerToken = address(e.makerToken());
        uint256 amount = e.TOKEN_PER_POINT() * e.SETTLED_POINTS();

        vm.expectRevert(bytes("harm not demonstrated: correct-token credit should be zero"));
        e.run();

        // The run was rolled back: nothing booked under the unrelated maker token,
        // the point tokens are still with the settler.
        assertEq(tm.userTokenBalanceMap(buyer, makerToken, POINT), 0, "no credit under the maker token");
        assertEq(e.pointToken().balanceOf(address(e)), amount, "settler keeps its point tokens");

        // The same settlement, made directly by the settler, is booked under the point token.
        DeliveryPlace dp = e.deliveryPlace();
        address offer = e.offerAddr();
        uint256 points = e.SETTLED_POINTS();
        vm.prank(address(e));
        dp.settleAskTaker(offer, points);
        uint256 correct = tm.userTokenBalanceMap(buyer, pointToken, POINT);
        uint256 wrong = tm.userTokenBalanceMap(buyer, makerToken, POINT);
        assertEq(correct, amount, "credit under the delivered point token");
        assertEq(wrong, 0, "nothing under the maker token");
        assertEq(e.pointToken().balanceOf(address(tm)), correct, "credit matches the tokens pulled in");
        console2.log("credit under point token", correct);
        console2.log("credit under maker token", wrong);
    }

    /// An honest settlement still works: the tokens move to the TokenManager and the offer
    /// authority's PointToken balance under that same token grows by exactly that amount,
    /// across two partial settlements.
    function test_patched_settlementCreditsDeliveredToken() public {
        MockToken pointToken = new MockToken();
        MockToken makerToken = new MockToken();
        TokenManager tm = new TokenManager();
        DeliveryPlace dp = new DeliveryPlace(tm);

        address offer = address(0x1003);
        address authority = address(0x2004);
        address settler = address(0x3005);
        dp.setup(offer, authority, address(makerToken), address(pointToken), 1e16);

        pointToken.mint(settler, 1000 * 1e16);
        vm.prank(settler);
        pointToken.approve(address(tm), type(uint256).max);

        vm.prank(settler);
        dp.settleAskTaker(offer, 400);
        assertEq(tm.userTokenBalanceMap(authority, address(pointToken), POINT), 400 * 1e16, "first settlement");

        vm.prank(settler);
        dp.settleAskTaker(offer, 600);
        assertEq(tm.userTokenBalanceMap(authority, address(pointToken), POINT), 1000 * 1e16, "both settlements");
        assertEq(tm.userTokenBalanceMap(authority, address(makerToken), POINT), 0, "maker token untouched");
        assertEq(pointToken.balanceOf(address(tm)), 1000 * 1e16, "tokens pulled in");
        assertEq(pointToken.balanceOf(settler), 0, "settler paid in full");

        // Zero points settles nothing and credits nothing.
        vm.prank(settler);
        dp.settleAskTaker(offer, 0);
        assertEq(tm.userTokenBalanceMap(authority, address(pointToken), POINT), 1000 * 1e16, "no change");
    }
}
