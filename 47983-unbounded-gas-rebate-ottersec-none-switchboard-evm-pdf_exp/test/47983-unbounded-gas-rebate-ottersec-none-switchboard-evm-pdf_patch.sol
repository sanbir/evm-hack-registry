// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Aggregator.saveResult caps the
// gas it counts in the rebate at the constant MAX_REBATE_GAS (20000), the "constant boundary
// on spent gas" OtterSec recommended and Switchboard reported as fixed. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Aggregator, Exploit} from "../patch/src/test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf.sol";

contract OracleCaller {
    function fund(Aggregator agg) external payable {
        (bool ok,) = address(agg).call{value: msg.value}("");
        require(ok, "fund");
    }

    function save(Aggregator agg, int256 result) external {
        agg.saveResult(address(agg), address(0xBEEF), result);
    }

    receive() external payable {}
}

// Patch verification for finding 47983 (unbounded gas rebate in Aggregator.saveResult).
// The control (the uncapped rebate is paid on the original code) is the PoC's own test,
// test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract UnboundedGasRebatePatchTest is Test {
    uint256 constant UNCAPPED_GAS = 36357; // gas the vulnerable run counts (control log)
    uint256 constant BUILDER_PRICE = 100 gwei;

    /// Same attack, patched Aggregator: the rebate counts at most 20000 gas, so the exploit's
    /// check that it was paid for the full uncapped gas fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Aggregator agg = exploit.agg();
        assertEq(agg.MAX_REBATE_GAS(), 20_000, "cap");

        vm.deal(address(this), 1 ether);
        vm.expectRevert(bytes("gas above the cap"));
        exploit.run{value: 1 ether}();

        // Nothing moved: the caller holds no rebate, the aggregator paid nothing.
        assertEq(address(exploit).balance, 0, "no rebate received");
        assertEq(agg.rebatePaid(), 0, "no rebate paid");
        assertEq(agg.balanceLeftForInterval(), 1 ether, "interval balance intact");
        assertEq(address(this).balance, 1 ether, "seed returned");
    }

    /// The harm itself: the same saveResult call on a funded patched pot. The rebate is
    /// bounded by reward + MAX_REBATE_GAS * price however much gas the call measures, so
    /// the pot pays 2000000000000001 wei instead of the uncapped 3635700000000001 wei.
    function test_patched_rebateBoundedByConstantGas() public {
        OracleCaller caller = new OracleCaller();
        Aggregator agg = new Aggregator();
        caller.fund{value: 1 ether}(agg);

        caller.save(agg, int256(2000 ether)); // tx.gasprice == 0 -> 100 gwei builder price

        uint256 capped = 1 + agg.MAX_REBATE_GAS() * BUILDER_PRICE;
        assertEq(agg.gasUsed(), agg.MAX_REBATE_GAS(), "counted gas capped");
        assertEq(agg.rebatePaid(), capped, "rebate = reward + 20000 * price");
        assertEq(address(caller).balance, capped, "caller paid the capped rebate");
        assertEq(address(agg).balance, 1 ether - capped, "pot loses only the capped rebate");
        assertLt(capped, 1 + UNCAPPED_GAS * BUILDER_PRICE, "less than the uncapped rebate");
        console2.log("cappedRebate", agg.rebatePaid());
        console2.log("uncappedRebate", 1 + UNCAPPED_GAS * BUILDER_PRICE);
    }

    /// An honest oracle paying a real gas price still gets reward + gas * price, exactly as
    /// before, as long as the work stays under the cap; the result is stored.
    function test_patched_honestOracleStillPaid() public {
        OracleCaller caller = new OracleCaller();
        Aggregator agg = new Aggregator();
        caller.fund{value: 1 ether}(agg);
        vm.txGasPrice(1 gwei);

        caller.save(agg, int256(1)); // first save: cold writes, measured gas above the cap
        uint256 first = agg.rebatePaid();
        assertEq(first, 1 + agg.MAX_REBATE_GAS() * 1 gwei, "first rebate capped at 20000 gas");

        caller.save(agg, int256(42)); // warm writes: measured gas below the cap, paid in full
        uint256 second = agg.rebatePaid();
        uint256 counted = agg.gasUsed();
        assertGt(counted, 0, "gas counted");
        assertLt(counted, agg.MAX_REBATE_GAS(), "under the cap");
        assertEq(second, 1 + counted * 1 gwei, "uncapped formula under the cap");
        assertEq(agg.lastResult(), 42, "result saved");
        assertEq(address(caller).balance, first + second, "oracle paid both rebates");
        assertEq(agg.balanceLeftForInterval(), 1 ether - first - second, "interval balance accounted");
        console2.log("secondCountedGas", counted);
        console2.log("secondRebate", second);
    }
}
