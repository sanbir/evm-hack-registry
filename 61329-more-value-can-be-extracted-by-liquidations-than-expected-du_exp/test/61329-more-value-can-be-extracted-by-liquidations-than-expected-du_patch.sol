// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): normalizedToFull
// multiplies by the user's ERC-6909 balance of the tokenId, the fix VII Finance
// shipped in commit b7549f2. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/61329-more-value-can-be-extracted-by-liquidations-than-expected-du.sol";

// Patch verification for finding 61329 (normalizedToFull uses totalSupply, so a
// partial owner is seized more value than requested).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61329-more-value-can-be-extracted-by-liquidations-than-expected-du_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vii61329PatchTest is Test {
    /// Same attack, patched wrapper: the value-denominated transfer of 75 seizes
    /// 25 of tokenId1 and 50 of tokenId2. The PoC's run() still requires the old
    /// surplus, so that call reverts and no extra value is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC721WrapperBase wrapper = e.wrapper();
        ValueToken valueToken = e.valueToken();
        address borrower = address(e);
        address borrower2 = e.BORROWER2();
        address liquidator = e.LIQUIDATOR();

        wrapper.seedWrap(e.TOKEN_ID_1(), borrower, e.SUPPLY());
        wrapper.seedWrap(e.TOKEN_ID_2(), borrower, e.SUPPLY());
        vm.startPrank(borrower);
        wrapper.enableTokenIdAsCollateral(e.TOKEN_ID_1());
        wrapper.enableTokenIdAsCollateral(e.TOKEN_ID_2());
        wrapper.transferTokenId(borrower2, e.TOKEN_ID_1(), e.SUPPLY() / 2);

        assertEq(wrapper.balanceOf(borrower), 150, "setup: remaining value 150");
        wrapper.transfer(liquidator, 75);
        vm.stopPrank();

        uint256 liqT1 = wrapper.balanceOf(liquidator, e.TOKEN_ID_1());
        uint256 liqT2 = wrapper.balanceOf(liquidator, e.TOKEN_ID_2());
        assertEq(liqT1, 25, "tokenId1: 75 * 50 / 150");
        assertEq(liqT2, 50, "tokenId2: 75 * 100 / 150");
        assertEq(liqT1 + liqT2, 75, "liquidator got the requested 75");
        assertEq(wrapper.balanceOf(borrower, e.TOKEN_ID_1()), 25, "borrower keeps 25 of tokenId1");
        assertEq(wrapper.balanceOf(borrower, e.TOKEN_ID_2()), 50, "borrower keeps 50 of tokenId2");
        assertEq(wrapper.balanceOf(borrower), 75, "borrower remaining value 75");
        assertEq(wrapper.balanceOf(borrower2, e.TOKEN_ID_1()), 50, "other holder of tokenId1 untouched");
        assertEq(valueToken.balanceOf(liquidator), 0, "no surplus marked");

        Exploit e2 = new Exploit();
        vm.expectRevert(bytes("harm: liquidator should get more than requested"));
        e2.run();
        assertEq(e2.valueToken().balanceOf(e2.LIQUIDATOR()), 0, "reverted run mints no profit");
        assertEq(e2.wrapper().balanceOf(e2.LIQUIDATOR(), e2.TOKEN_ID_1()), 0, "reverted run seizes nothing");
    }

    /// Honest value-denominated transfers still move a proportional share of
    /// each owned tokenId: full ownership stays exact, and a partial owner is
    /// seized only the requested unit-of-account amount.
    function test_patched_partialAndFullTransfersStayExact() public {
        ERC721WrapperBase wrapper = new ERC721WrapperBase();
        address holder = address(this);
        address other = address(0xB0B2);
        address recipient = address(0xA11CE);

        wrapper.seedWrap(1, holder, 100);
        wrapper.seedWrap(2, holder, 100);
        wrapper.enableTokenIdAsCollateral(1);
        wrapper.enableTokenIdAsCollateral(2);

        assertEq(wrapper.normalizedToFull(holder, 1, 100, 200), 50, "full ownership: half of 100");
        assertTrue(wrapper.transfer(recipient, 100), "full-ownership transfer");
        assertEq(wrapper.balanceOf(recipient, 1) + wrapper.balanceOf(recipient, 2), 100, "full ownership: exact 100");
        assertEq(wrapper.balanceOf(holder), 100, "holder remaining 100");

        wrapper.transferTokenId(other, 1, 25);
        assertEq(wrapper.balanceOf(holder), 75, "after partial send: 25 + 50");
        assertEq(wrapper.normalizedToFull(holder, 1, 75, 75), 25, "partial id scales by remaining 25");
        assertEq(wrapper.normalizedToFull(holder, 2, 75, 75), 50, "full id scales by remaining 50");

        wrapper.transfer(recipient, 75);
        assertEq(wrapper.balanceOf(holder, 1), 0, "holder tokenId1 emptied");
        assertEq(wrapper.balanceOf(holder, 2), 0, "holder tokenId2 emptied");
        assertEq(wrapper.balanceOf(recipient, 1), 75, "recipient got remaining tokenId1");
        assertEq(wrapper.balanceOf(recipient, 2), 100, "recipient got remaining tokenId2");
        assertEq(wrapper.balanceOf(other, 1), 25, "other holder still has 25");
    }
}
