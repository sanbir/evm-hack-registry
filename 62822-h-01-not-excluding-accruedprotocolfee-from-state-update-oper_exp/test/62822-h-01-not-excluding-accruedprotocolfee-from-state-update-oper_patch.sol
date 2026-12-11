// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Covenant._calculateMarketState
// removes the accrued protocol fee from baseTokenSupply before redeem uses it, the fix
// Covenant shipped in LatentSwapLogic._calculateMarketState. Everything else is the
// vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    Covenant,
    MiniToken,
    RedeemParams
} from "../patch/src/test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper.sol";

// Patch verification for finding 62822 (full redeem underflows once protocol fees are on).
// The control (the full redeem reverts on the original code and the base supply stays
// locked) is the PoC's own test,
// test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper_exp.sol.
//
// Run offline: forge test --offline -vv
contract CovenantFullRedeemPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant MARKET_ID = 1;
    uint256 internal constant BASE_SUPPLY = 1_000_000 ether;
    uint256 internal constant Z_SUPPLY = 400_000 ether;
    uint256 internal constant A_SUPPLY = 600_000 ether;
    uint256 internal constant FEE_RATE_BP = 100; // 1%
    uint256 internal constant FEE = 10_000 ether; // 1% of BASE_SUPPLY

    function _fullRedeem() internal pure returns (RedeemParams memory) {
        return RedeemParams({marketId: MARKET_ID, aTokenAmountIn: A_SUPPLY, zTokenAmountIn: Z_SUPPLY});
    }

    /// Same run, patched Covenant: the full redeem no longer underflows, so the run's
    /// own check that it reverted fails and nothing is marked as locked. The same
    /// full redeem on the same Covenant then pays out and empties the market.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Covenant covenant = Covenant(e.covenantAddr());
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("full redeem must underflow-revert when fees are on"));
        e.run();

        // No locked base supply was recorded.
        assertEq(marker.balanceOf(SINK), 0, "no LOCKED-BASE marked at the sink");
        assertFalse(e.fullRedeemReverted(), "run rolled back");

        // Replay the run's steps directly: fees on, market seeded, final redeemer redeems everything.
        covenant.setProtocolFeeRate(FEE_RATE_BP);
        covenant.initMarket(MARKET_ID, BASE_SUPPLY, Z_SUPPLY, A_SUPPLY);
        uint256 amountOut = covenant.redeem(_fullRedeem());

        // HARM GONE: the last redeemer is paid the supply net of the 1% fee and nothing stays locked.
        assertEq(amountOut, BASE_SUPPLY - FEE, "full redeem pays 990,000");
        assertEq(covenant.baseSupplyOf(MARKET_ID), 0, "base supply fully redeemed, nothing locked");
    }

    /// Full redeem pays baseSupply minus the accrued fee for any fee rate, including 0.
    function test_patched_fullRedeemPaysSupplyNetOfFee() public {
        uint256[4] memory rates = [uint256(0), 1, 100, 1_250];
        for (uint256 i; i < rates.length; ++i) {
            Covenant covenant = new Covenant();
            covenant.setProtocolFeeRate(rates[i]);
            covenant.initMarket(MARKET_ID, BASE_SUPPLY, Z_SUPPLY, A_SUPPLY);

            uint256 fee = (BASE_SUPPLY * rates[i]) / 10_000;
            uint256 amountOut = covenant.redeem(_fullRedeem());

            assertEq(amountOut, BASE_SUPPLY - fee, "amountOut = baseSupply - fee");
            assertEq(amountOut + fee, BASE_SUPPLY, "payout + fee account for the whole supply");
            assertEq(covenant.baseSupplyOf(MARKET_ID), 0, "market emptied");
        }
    }

    /// A non-full redeem still accrues the fee: it moves out of baseSupply (into
    /// protocolFeeGrowth) exactly once.
    function test_patched_partialRedeemAccruesFeeOnce() public {
        Covenant covenant = new Covenant();
        covenant.setProtocolFeeRate(FEE_RATE_BP);
        covenant.initMarket(MARKET_ID, BASE_SUPPLY, Z_SUPPLY, A_SUPPLY);

        RedeemParams memory rp = RedeemParams({marketId: MARKET_ID, aTokenAmountIn: 1 ether, zTokenAmountIn: 1 ether});
        uint256 amountOut = covenant.redeem(rp);

        assertEq(amountOut, 0, "this reduced model pays only on a full redeem");
        assertEq(covenant.baseSupplyOf(MARKET_ID), BASE_SUPPLY - FEE, "fee taken out of baseSupply once");
    }
}
