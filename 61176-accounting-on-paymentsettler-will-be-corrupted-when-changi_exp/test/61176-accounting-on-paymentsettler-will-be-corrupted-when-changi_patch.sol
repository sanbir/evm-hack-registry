// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PaymentSettler.accrueFee()
// normalizes each fee to a fixed 18-decimal USD unit using the active stablecoin's
// decimals, and accruedFeesUsd18() returns that stored value as is. Everything else,
// including changeStablecoin(), PaymentSettlerFixed and the Exploit, is the vulnerable file.
import "../patch/src/test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi.sol";

// Patch verification for finding 61176 (PaymentSettler accounting corrupted when the
// stablecoin is changed to one with different decimals).
// The control (the corruption happens on the original code) is the PoC's own test,
// test/61176-accounting-on-paymentsettler-will-be-corrupted-when-changi_exp.sol.
//
// Run offline: forge test --offline -vv
contract PaymentSettlerDecimalPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched settler: the 100 USD booked while the 6-decimal stablecoin was
    /// active is still 100 USD after the swap to the 8-decimal stablecoin.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        // The contracts run() created, in its fixed CREATE order.
        address usdc8 = vm.computeCreateAddress(address(e), 2);
        PaymentSettler settler = PaymentSettler(vm.computeCreateAddress(address(e), 3));
        assertEq(settler.stablecoin(), usdc8, "the swap to the 8-decimal stablecoin happened");

        // The settler's books still hold 100 USD (stored in 18-decimal USD).
        assertEq(settler.accruedFees(), 100e18, "stored accrual is 100 USD in 18 decimals");
        assertEq(settler.accruedFeesUsd18(), 100e18, "settler still reports 100 USD");

        // The exploit's own measurement: no divergence.
        assertEq(e.correctUsd18(), 100e18, "before the swap: 100 USD");
        assertEq(e.corruptedUsd18(), 100e18, "after the swap: still 100 USD (was 1 USD)");
        assertEq(e.errorUsd18(), 0, "no accounting error (was 99 USD)");
        assertEq(e.marker().balanceOf(SINK), 0, "nothing minted to the corruption probe");
    }

    /// Honest use: fees accrue in whichever stablecoin is active, and the total keeps its
    /// USD value through several swaps between 6, 8 and 18 decimals.
    function test_patched_feesAcrossStablecoinsStayCorrect() public {
        MiniToken usdc6 = new MiniToken("USDC", 6);
        MiniToken usdx8 = new MiniToken("USDX", 8);
        MiniToken usds18 = new MiniToken("USDS", 18);
        PaymentSettler settler = new PaymentSettler(address(usdc6));

        settler.accrueFee(100e6); // 100 USD in 6-decimal units
        assertEq(settler.accruedFeesUsd18(), 100e18, "100 USD booked at 6 decimals");

        settler.changeStablecoin(address(usdx8));
        assertEq(settler.accruedFeesUsd18(), 100e18, "unchanged after swap to 8 decimals");
        settler.accrueFee(50e8); // 50 USD in 8-decimal units
        assertEq(settler.accruedFeesUsd18(), 150e18, "150 USD after a fee in the 8-decimal token");

        settler.changeStablecoin(address(usds18));
        settler.accrueFee(25e18); // 25 USD in 18-decimal units
        assertEq(settler.accruedFeesUsd18(), 175e18, "175 USD after a fee in the 18-decimal token");

        settler.changeStablecoin(address(usdc6));
        assertEq(settler.accruedFeesUsd18(), 175e18, "unchanged after swapping back to 6 decimals");
        assertEq(settler.accruedFees(), 175e18, "stored value is the 18-decimal USD total");
    }
}
