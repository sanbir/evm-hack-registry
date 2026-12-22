// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {
    Exploit,
    MiniToken,
    Pool,
    SY,
    YT,
    PendlePTLib
} from "../patch/src/test/62492-h-11-missing-slippage-protection-in-expired-pt-redemption-ca.sol";

// Patched PendlePTLib: redeemExpiredPT takes a caller-supplied minTokenOut and passes it to
// sy.redeem instead of 0. The control is the PoC's own test_exploit_sandwich_userLoses
// (original code, same contract names), which must still pass.
contract PoC_62492_ExpiredPtNoSlippage_Patch is Test {
    uint256 internal constant R_SY = 100_000 ether;
    uint256 internal constant R_OUT = 100_000 ether;
    uint256 internal constant NET_PT = 1_000 ether;
    uint256 internal constant FRONTRUN_SY = 100_000 ether;

    MiniToken syToken;
    MiniToken outToken;
    MiniToken pt;
    Pool pool;
    SY sy;
    YT yt;
    PendlePTLib lib;

    function _deploy() internal {
        syToken = new MiniToken("SY");
        outToken = new MiniToken("sUSDe");
        pt = new MiniToken("PT");
        pool = new Pool(syToken, outToken, R_SY, R_OUT);
        sy = new SY(syToken, outToken, pool);
        yt = new YT(pt, syToken);
        lib = new PendlePTLib();
        syToken.mint(address(pool), R_SY);
        outToken.mint(address(pool), R_OUT);
    }

    function _fairOut() internal pure returns (uint256) {
        return R_OUT - (R_SY * R_OUT) / (R_SY + NET_PT);
    }

    // Same Exploit, same run(): the floor-less redeemExpiredPT(…5 args) it calls no longer
    // exists, so the sandwiched redemption cannot happen and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes(""));
        e.run();

        // Nothing was redeemed at the skewed rate and no loss was recorded.
        assertEq(e.victimOut(), 0, "no sandwiched redemption");
        assertEq(e.attackerSyProfit(), 0, "no sandwich profit");
        assertEq(address(e.lossMarker()), address(0), "no loss marker minted");
    }

    // The sandwich the finding describes, against the patched lib: the victim's redemption
    // carries a floor quoted before the front-run (99% of fair), so the skewed swap reverts and
    // the victim keeps the PT.
    function test_patched_sandwichedRedemptionRevertsAtFloor() public {
        _deploy();
        uint256 minTokenOut = (_fairOut() * 99) / 100;

        syToken.mint(address(this), FRONTRUN_SY);
        syToken.approve(address(pool), type(uint256).max);
        pool.sellSy(FRONTRUN_SY); // front-run skews the pool

        pt.mint(address(lib), NET_PT);
        vm.expectRevert(bytes("SY: insufficient out"));
        lib.redeemExpiredPT(pt, yt, sy, address(outToken), NET_PT, minTokenOut);

        assertEq(pt.balanceOf(address(lib)), NET_PT, "victim PT not burned");
        assertEq(outToken.balanceOf(address(lib)), 0, "nothing paid out at the bad rate");
        emit log_named_decimal_uint("floor (99% of fair)", minTokenOut, 18);
    }

    // Honest flow: with a fair pool the same floor passes and the redeemer gets the fair amount.
    function test_patched_fairRedemptionWithFloorSucceeds() public {
        _deploy();
        uint256 fair = _fairOut();
        uint256 minTokenOut = (fair * 99) / 100;

        pt.mint(address(lib), NET_PT);
        uint256 got = lib.redeemExpiredPT(pt, yt, sy, address(outToken), NET_PT, minTokenOut);

        emit log_named_decimal_uint("redeemed (fair pool)", got, 18);
        assertEq(got, fair, "fair redemption amount");
        assertEq(outToken.balanceOf(address(lib)), fair, "lib received the exit token");
        assertEq(pt.balanceOf(address(yt)), NET_PT, "PT routed to YT");
    }
}
