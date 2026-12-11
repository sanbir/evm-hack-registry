// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElytraOracleV1.updateElyAssetPrice
// computes tempElyAssetPrice as (totalValueInProtocol * 1e18) / elyAssetSupply, the 18-decimal
// scale the Pashov Audit Group recommendation asks for. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    ElytraOracleV1,
    ElytraOracleV1Fixed,
    MiniToken
} from "../patch/src/test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe.sol";

// Patch verification for finding 63546 (Elytra H-03: elyAsset price computed without the 1e18 scale).
// The control (the fee is lost on the original code) is the PoC's own test,
// test/63546-h-03-scaling-error-in-elyasset-price-calculation-leads-to-fe_exp.sol.
//
// Run offline: forge test --offline -vv
contract ElytraScalingFeeLossPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant OLD_PRICE = 1e18;
    uint256 internal constant TOTAL_VALUE = 2000e18;
    uint256 internal constant ELY_SUPPLY = 1000e18;
    uint256 internal constant FEE_BPS = 1000;

    /// Same run, patched oracle: the price is 2e18, the fee branch fires and 100e18 of fee is
    /// accrued, so the exploit's check that the oracle accrued zero fee fails and nothing is
    /// marked as foregone.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ElytraOracleV1 vuln = e.vuln();
        MiniToken marker = e.marker();

        vm.expectRevert(bytes("vuln should accrue zero fee"));
        e.run();

        // The run was rolled back: no foregone fee marked to the sink.
        assertEq(marker.balanceOf(SINK), 0, "nothing foregone");
        assertEq(marker.totalSupply(), 0, "no marker minted");
        assertEq(e.foregoneFee(), 0, "foregoneFee not set");

        // The same update on the patched oracle accrues the full owed fee.
        vuln.updateElyAssetPrice(TOTAL_VALUE, ELY_SUPPLY);
        assertEq(vuln.lastProtocolFeeInHYPE(), 100e18, "patched oracle accrues 100e18");
        console2.log("patched fee accrued (wei)", vuln.lastProtocolFeeInHYPE());
    }

    /// The patched oracle charges the fee only on a real price increase, and on every input
    /// it matches the PoC's correctly scaled reference oracle.
    function test_patched_feeAccruesOnlyOnPriceIncrease() public {
        ElytraOracleV1 oracle = new ElytraOracleV1(OLD_PRICE, FEE_BPS);
        ElytraOracleV1Fixed ref = new ElytraOracleV1Fixed(OLD_PRICE, FEE_BPS);

        // Price unchanged (1.0): no fee.
        oracle.updateElyAssetPrice(1000e18, 1000e18);
        assertEq(oracle.lastProtocolFeeInHYPE(), 0, "flat price: no fee");

        // Price down (0.9): no fee.
        oracle.updateElyAssetPrice(900e18, 1000e18);
        assertEq(oracle.lastProtocolFeeInHYPE(), 0, "lower price: no fee");

        // Price up 5% (1.05): reward 0.05e18 * 1000 = 50e18, fee 10% = 5e18.
        oracle.updateElyAssetPrice(1050e18, 1000e18);
        assertEq(oracle.lastProtocolFeeInHYPE(), 5e18, "5% gain: 5e18 fee");

        // Same result as the reference oracle on a spread of inputs.
        uint256[4] memory totals = [uint256(1000e18), 1234e18, 2000e18, 999e18];
        uint256[4] memory supplies = [uint256(1000e18), 1000e18, 1000e18, 500e18];
        for (uint256 i; i < totals.length; ++i) {
            oracle.updateElyAssetPrice(totals[i], supplies[i]);
            ref.updateElyAssetPrice(totals[i], supplies[i]);
            assertEq(oracle.lastProtocolFeeInHYPE(), ref.lastProtocolFeeInHYPE(), "matches reference");
        }
    }
}
