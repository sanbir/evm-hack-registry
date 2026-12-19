// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched MarginCallPrimary: liquidate reverts TooManyHints() when
// shortHintArray.length > 10, the bound Ditto shipped in PrimaryLiquidationFacet.
// The Exploit contract in this file is otherwise the original attack.
import "../patch/src/test/27473-margin-callers-can-drain-the-tapp-during-liquidation-by-will.sol";

// The control (the 401-hint walk is paid by the TAPP on the original code) is
// test/27473-margin-callers-can-drain-the-tapp-during-liquidation-by-will_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding27473PatchTest is Test {
    address internal constant SHORTER = 0x000000000000000000000000000000000000bEEF;

    function setUp() public {
        // Same basefee the original test sets. Foundry's default of 0 would zero a reimbursement.
        vm.fee(1 gwei);
    }

    /// Same 401-hint liquidation. The length check reverts before the walk, so the TAPP pays nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.margin())), e.TAPP(), "setup: TAPP funded");
        assertEq(e.token().balanceOf(address(e)), 0, "setup: caller holds nothing");

        vm.expectRevert(abi.encodeWithSignature("TooManyHints()"));
        e.run();

        assertEq(e.token().balanceOf(address(e.margin())), e.TAPP(), "TAPP untouched");
        assertEq(e.token().balanceOf(address(e)), 0, "caller received nothing");
        assertEq(e.margin().startingShortId(), 0, "the hint walk never ran");
        assertEq(e.margin().lastGasFee(), 0, "no gas fee was billed");
    }

    /// A one-hint liquidation and a walk of exactly ten hints still complete and are reimbursed.
    /// Eleven hints revert and leave that pool untouched.
    function test_patched_boundedHintsStillLiquidate() public {
        (EscrowToken oneToken, MarginCallPrimary oneMargin) = _fresh();
        uint16[] memory oneHint = new uint16[](1);
        oneHint[0] = 1;
        (uint88 oneFee,) = oneMargin.liquidate(address(0), SHORTER, 1, oneHint);
        assertGt(oneFee, 0, "one hint is reimbursed");
        assertLt(oneFee, 0.0002 ether, "one hint does not drain the pool");
        assertEq(oneToken.balanceOf(address(this)), oneFee, "caller received the one-hint fee");
        assertEq(oneToken.balanceOf(address(oneMargin)), 0.01 ether - oneFee, "TAPP kept the rest");
        assertEq(oneMargin.startingShortId(), 1, "the valid hint was recorded");
        emit log_named_uint("oneHintFee", oneFee);

        (EscrowToken tenToken, MarginCallPrimary tenMargin) = _fresh();
        (uint88 tenFee,) = tenMargin.liquidate(address(0), SHORTER, 1, _hints(10));
        assertGt(tenFee, oneFee, "ten hints cost more than one");
        assertLt(tenFee, 0.0002 ether, "the capped walk stays far under the 401-hint bill");
        assertEq(tenToken.balanceOf(address(this)), tenFee, "caller received the ten-hint fee");
        assertEq(tenToken.balanceOf(address(tenMargin)), 0.01 ether - tenFee, "ten-hint TAPP kept the rest");
        assertEq(tenMargin.startingShortId(), 1, "a ten-hint walk still finds the short");
        emit log_named_uint("tenHintFee", tenFee);

        (EscrowToken elevenToken, MarginCallPrimary elevenMargin) = _fresh();
        vm.expectRevert(abi.encodeWithSignature("TooManyHints()"));
        elevenMargin.liquidate(address(0), SHORTER, 1, _hints(11));
        assertEq(elevenToken.balanceOf(address(elevenMargin)), 0.01 ether, "eleven hints leave the TAPP untouched");
        assertEq(elevenMargin.startingShortId(), 0, "eleven hints never walk");
    }

    function _fresh() internal returns (EscrowToken token, MarginCallPrimary margin) {
        token = new EscrowToken();
        margin = new MarginCallPrimary(address(token));
        token.mint(address(margin), 0.01 ether);
    }

    /// `n` hints: distinct dead ids, then the valid short at id 1.
    function _hints(uint256 n) internal pure returns (uint16[] memory hints) {
        hints = new uint16[](n);
        for (uint256 i = 0; i < n - 1; i++) hints[i] = uint16(i + 2);
        hints[n - 1] = 1;
    }
}
