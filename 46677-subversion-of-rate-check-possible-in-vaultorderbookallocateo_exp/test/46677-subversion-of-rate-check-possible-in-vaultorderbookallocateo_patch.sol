// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultOrderbook.allocateOrder adds
// each campaign's rate to tokenToRate[campaignToToken(campaignId)], the fix Royco shipped in
// commit f455475d. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo.sol";

// Patch verification for finding 46677 (Royco VaultOrderbook.allocateOrder cache key).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46677-subversion-of-rate-check-possible-in-vaultorderbookallocateo_exp.sol.
//
// Run: forge test --offline -vv
contract Finding46677PatchTest is Test {
    bytes32 constant REAL_ID = keccak256("real");
    bytes32 constant DUMMY_ID = keccak256("dummy");

    function _order(Exploit e, address[] memory tokens, uint256[] memory rates)
        internal
        view
        returns (VaultOrderbook.Order memory)
    {
        return VaultOrderbook.Order({
            ap: address(e.lp()), targetVault: address(e.vault()), tokensRequested: tokens, tokenRatesRequested: rates
        });
    }

    function _one(address token, uint256 rate) internal pure returns (address[] memory t, uint256[] memory r) {
        t = new address[](1);
        t[0] = token;
        r = new uint256[](1);
        r[0] = rate;
    }

    /// Same attack, patched book: the dummy campaign's 1,000 rate is credited to the DUMMY token,
    /// REAL's cached rate stays 0, and the 100 REAL requirement reverts the fill.
    function test_patched_exploitBlocked() public {
        // 1) The PoC's own Exploit, unchanged: run() reverts inside allocateOrder.
        Exploit e = new Exploit();
        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        e.run();
        assertEq(e.base().balanceOf(address(this)), 0, "allocator got no BASE");
        assertEq(e.book().taken(), 0, "order not filled");
        assertEq(e.profit(), 0, "no profit");

        // 2) The same fill with the LP's deposit funded outside the reverting call, so the
        //    victim's balance can be checked after the attempt.
        Exploit e2 = new Exploit();
        e2.vault().setCampaign(REAL_ID, address(e2.realReward()), 0);
        e2.vault().setCampaign(DUMMY_ID, address(e2.dummy()), 1000 ether);
        e2.base().mint(address(e2.lp()), 1000 ether);
        e2.lp().approveToken(e2.base(), address(e2.book()), 1000 ether);
        (address[] memory t, uint256[] memory r) = _one(address(e2.realReward()), 100 ether);
        bytes32[] memory campaigns = new bytes32[](1);
        campaigns[0] = DUMMY_ID;

        VaultOrderbook book = e2.book();
        VaultOrderbook.Order memory order = _order(e2, t, r);
        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        book.allocateOrder(order, campaigns, 1000 ether);

        assertEq(e2.base().balanceOf(address(e2.lp())), 1000 ether, "LP keeps its 1,000 BASE");
        assertEq(e2.base().allowance(address(e2.lp()), address(book)), 1000 ether, "approval untouched");
        assertEq(e2.base().balanceOf(address(this)), 0, "allocator got nothing");
        assertEq(book.taken(), 0, "order not filled");
        assertEq(book.tokenToRate(address(e2.realReward())), 0, "REAL cache not polluted");
    }

    /// An honest fill still works: a REAL campaign that pays 150 satisfies a request for 100 REAL.
    function test_patched_honestFillStillWorks() public {
        Exploit e = new Exploit();
        e.vault().setCampaign(REAL_ID, address(e.realReward()), 150 ether);
        e.base().mint(address(e.lp()), 1000 ether);
        e.lp().approveToken(e.base(), address(e.book()), 1000 ether);
        (address[] memory t, uint256[] memory r) = _one(address(e.realReward()), 100 ether);
        bytes32[] memory campaigns = new bytes32[](1);
        campaigns[0] = REAL_ID;

        e.book().allocateOrder(_order(e, t, r), campaigns, 1000 ether);

        assertEq(e.base().balanceOf(address(this)), 1000 ether, "allocator received the fill");
        assertEq(e.base().balanceOf(address(e.lp())), 0, "LP deposit used");
        assertEq(e.book().taken(), 1000 ether, "order filled");
        assertEq(e.book().tokenToRate(address(e.realReward())), 0, "cache cleared");
    }

    /// Campaigns no longer have to be passed in the order of tokensRequested: each rate lands on
    /// its own token. Two tokens, campaigns passed in reverse order, both requirements met.
    function test_patched_campaignOrderIndependent() public {
        Exploit e = new Exploit();
        e.vault().setCampaign(REAL_ID, address(e.realReward()), 100 ether);
        e.vault().setCampaign(DUMMY_ID, address(e.dummy()), 5 ether);
        e.base().mint(address(e.lp()), 1000 ether);
        e.lp().approveToken(e.base(), address(e.book()), 1000 ether);

        address[] memory t = new address[](2);
        t[0] = address(e.realReward());
        t[1] = address(e.dummy());
        uint256[] memory r = new uint256[](2);
        r[0] = 100 ether;
        r[1] = 5 ether;
        bytes32[] memory campaigns = new bytes32[](2);
        campaigns[0] = DUMMY_ID; // reverse of tokensRequested
        campaigns[1] = REAL_ID;

        e.book().allocateOrder(_order(e, t, r), campaigns, 1000 ether);
        assertEq(e.book().taken(), 1000 ether, "order filled");
        assertEq(e.base().balanceOf(address(this)), 1000 ether, "allocator received the fill");

        // And a campaign set that pays REAL less than requested still reverts.
        Exploit e3 = new Exploit();
        e3.vault().setCampaign(REAL_ID, address(e3.realReward()), 99 ether);
        e3.base().mint(address(e3.lp()), 1000 ether);
        e3.lp().approveToken(e3.base(), address(e3.book()), 1000 ether);
        (address[] memory t3, uint256[] memory r3) = _one(address(e3.realReward()), 100 ether);
        bytes32[] memory c3 = new bytes32[](1);
        c3[0] = REAL_ID;
        VaultOrderbook book3 = e3.book();
        VaultOrderbook.Order memory order3 = _order(e3, t3, r3);
        vm.expectRevert(VaultOrderbook.OrderConditionsNotMet.selector);
        book3.allocateOrder(order3, c3, 1000 ether);
        assertEq(e3.base().balanceOf(address(e3.lp())), 1000 ether, "LP keeps its BASE");
    }
}
