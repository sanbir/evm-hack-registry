// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationDistributor
// ._handleLoanManagerCall passes the loan's protocol fee (Terms.FEE in this reduction)
// to Pool.loanLiquidation instead of 0, the fix Gondi shipped ("Passing protocol fee").
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import {
    Asset,
    Exploit,
    LiquidationDistributor,
    Pool,
    Terms
} from "../patch/src/test/35213-h-11-incorrect-protocol-fee-implementation-results-in-outsta.sol";

// Patch verification for finding 35213 (Gondi H-11, liquidation passes protocol fee 0).
// The control (the write-off happens on the original code) is the PoC's own test,
// test/35213-h-11-incorrect-protocol-fee-implementation-results-in-outsta_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35213PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
    }

    function _tranche(Pool pool, uint256 loanId) internal view returns (LiquidationDistributor.Tranche memory) {
        return LiquidationDistributor.Tranche({
            loanId: loanId,
            principalAmount: Terms.PRINCIPAL,
            aprBps: Terms.APR,
            accruedInterest: 0,
            lender: address(pool),
            startTime: block.timestamp
        });
    }

    /// Same run, patched distributor: the pool is told the real 2,000 bps fee, removes the
    /// net 800 bps APR, and the exploit's check that the fee was 0 reverts. Replaying the
    /// same liquidation on the same contracts leaves the open loan booked at 80 YIELD.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        assertEq(address(e), EXPLOIT, "exploit");
        Pool pool = e.pool();
        Asset asset = e.asset();
        LiquidationDistributor distributor = e.distributor();

        vm.expectRevert(bytes("fee"));
        e.run();

        // The whole run was rolled back: nothing written off.
        assertEq(asset.balanceOf(Terms.SINK), 0, "sink");
        assertEq(pool.writtenOff(), 0, "short");

        // The same two loans and the same liquidation call, on the patched contracts.
        pool.validateOffer(Terms.PRINCIPAL, Terms.APR, Terms.FEE);
        pool.validateOffer(Terms.PRINCIPAL, Terms.APR, Terms.FEE);
        assertEq(pool.sumApr(), Terms.TWO_NET_SUM, "opened");
        distributor._handleLoanManagerCall(_tranche(pool, 2), Terms.PRINCIPAL);

        assertEq(pool.lastProtocolFee(), Terms.FEE, "fee forwarded");
        assertEq(pool.sumApr(), Terms.FAIR_LEFT_SUM, "sumApr matches the open loan");
        assertEq(pool.bookedAnnual(), Terms.NET_YIELD, "booked 80");
        assertEq(asset.balanceOf(address(pool)), Terms.NET_YIELD, "pool keeps 80");
        assertEq(asset.balanceOf(Terms.SINK), 0, "nothing written off");
        assertEq(pool.writtenOff(), 0, "short 0");
        assertEq(asset.balanceOf(Terms.CLOSED), Terms.NET_YIELD, "closed loan paid 80");
        assertEq(pool.principalOutstanding(), Terms.PRINCIPAL, "one loan left");
        console2.log("patched sumApr left (units)");
        console2.log(uint256(pool.sumApr()) / 1 ether);
        console2.log("pool YIELD left");
        console2.log(asset.balanceOf(address(pool)) / 1 ether);
    }

    /// Liquidating both loans through the patched distributor closes the books exactly:
    /// sumApr and principal go to 0, each closed loan gets its 80 YIELD, nothing is
    /// written off. (With fee 0 the second liquidation would underflow sumApr.)
    function test_patched_liquidatingEveryLoanClosesTheBooks() public {
        Asset asset = new Asset();
        Pool pool = new Pool(asset);
        LiquidationDistributor distributor = new LiquidationDistributor(pool);
        asset.setMinter(address(pool));

        pool.validateOffer(Terms.PRINCIPAL, Terms.APR, Terms.FEE);
        pool.validateOffer(Terms.PRINCIPAL, Terms.APR, Terms.FEE);

        distributor._handleLoanManagerCall(_tranche(pool, 1), Terms.PRINCIPAL);
        assertEq(pool.sumApr(), Terms.FAIR_LEFT_SUM, "after first");
        distributor._handleLoanManagerCall(_tranche(pool, 2), Terms.PRINCIPAL);

        assertEq(pool.sumApr(), 0, "sumApr closed");
        assertEq(pool.principalOutstanding(), 0, "principal closed");
        assertEq(asset.balanceOf(address(pool)), 0, "all reserved yield paid out");
        assertEq(asset.balanceOf(Terms.CLOSED), Terms.NET_YIELD * 2, "80 per closed loan");
        assertEq(asset.balanceOf(Terms.SINK), 0, "nothing written off");
        assertEq(pool.writtenOff(), 0, "short 0");

        // A non-pool lender is still rejected.
        LiquidationDistributor.Tranche memory t = _tranche(pool, 3);
        t.lender = address(0xBEEF);
        vm.expectRevert(bytes("loan manager"));
        distributor._handleLoanManagerCall(t, Terms.PRINCIPAL);
    }
}
