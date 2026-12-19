// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): collect() reads the
// fee amounts before pool.transferFees, then burns those same amounts. Everything
// else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.sol";

// Patch verification for finding 24903 (TimeswapV2LiquidityToken.collect transfers
// zero fees, then burns the position). The control (the zero transfer and the burn
// happen on the original code) is the PoC's own test,
// test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los_exp.sol.
//
// Run offline: forge test --offline -vv
contract CollectZeroFeesPatchTest is Test {
    /// Same run, patched collect: the pool pays the real fees, so the exploit's
    /// check for a zero long0 transfer reverts and the burn is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockPool pool = exp.pool();
        TimeswapV2LiquidityToken lt = exp.lt();

        vm.expectRevert(bytes("harm: expected zero long0 transfer"));
        exp.run();

        // The run was rolled back: recipient still empty, fee position still seeded.
        assertEq(pool.long0Bal(exp.RECIPIENT()), 0, "long0 not paid");
        assertEq(pool.long1Bal(exp.RECIPIENT()), 0, "long1 not paid");
        assertEq(pool.shortBal(exp.RECIPIENT()), 0, "short not paid");
        (uint256 b0, uint256 b1, uint256 bs) = lt.getFeesOf(address(exp));
        assertEq(b0, exp.L0(), "long0 fees kept");
        assertEq(b1, exp.L1(), "long1 fees kept");
        assertEq(bs, exp.SHORT(), "short fees kept");
        assertFalse(lt.burned(address(exp)), "burn rolled back");
        console2.log("rolled back long0 fees");
        console2.log(b0);

        // The same position can still be collected: payout matches the burn.
        // RECIPIENT() is an external call, so read it before prank.
        address to = exp.RECIPIENT();
        vm.prank(address(exp));
        (uint256 c0, uint256 c1, uint256 cs) = lt.collect(_full(to));
        assertEq(c0, exp.L0(), "paid long0");
        assertEq(c1, exp.L1(), "paid long1");
        assertEq(cs, exp.SHORT(), "paid short");
        assertEq(pool.long0Bal(exp.RECIPIENT()), exp.L0(), "recipient long0");
        assertEq(pool.long1Bal(exp.RECIPIENT()), exp.L1(), "recipient long1");
        assertEq(pool.shortBal(exp.RECIPIENT()), exp.SHORT(), "recipient short");
        (b0, b1, bs) = lt.getFeesOf(address(exp));
        assertEq(b0, 0, "long0 burned");
        assertEq(b1, 0, "long1 burned");
        assertEq(bs, 0, "short burned");
        assertTrue(lt.burned(address(exp)), "burn flag");
        console2.log("honest collect long0");
        console2.log(c0);
    }

    /// A full collect pays the whole position. A partial collect pays only the
    /// requested amounts and leaves the rest of the position in place.
    function test_patched_collectPaysComputedFees() public {
        MockPool pool = new MockPool();
        TimeswapV2LiquidityToken lt = new TimeswapV2LiquidityToken(pool);
        address to = address(0xBEEF);
        pool.seed(100 ether, 50 ether, 25 ether);
        lt.seedFees(address(this), 100 ether, 50 ether, 25 ether);

        (uint256 c0, uint256 c1, uint256 cs) = lt.collect(_full(to));
        assertEq(c0, 100 ether, "full long0");
        assertEq(c1, 50 ether, "full long1");
        assertEq(cs, 25 ether, "full short");
        assertEq(pool.long0Bal(to), 100 ether, "full long0 paid");
        assertEq(pool.long1Bal(to), 50 ether, "full long1 paid");
        assertEq(pool.shortBal(to), 25 ether, "full short paid");
        assertEq(pool.long0Reserve(), 0, "long0 reserve spent");
        assertEq(pool.long1Reserve(), 0, "long1 reserve spent");
        assertEq(pool.shortReserve(), 0, "short reserve spent");
        (uint256 b0, uint256 b1, uint256 bs) = lt.getFeesOf(address(this));
        assertEq(b0, 0, "full long0 burned");
        assertEq(b1, 0, "full long1 burned");
        assertEq(bs, 0, "full short burned");
        assertTrue(lt.burned(address(this)), "full burn flag");

        MockPool pool2 = new MockPool();
        TimeswapV2LiquidityToken lt2 = new TimeswapV2LiquidityToken(pool2);
        address to2 = address(0xCAFE);
        pool2.seed(100 ether, 50 ether, 25 ether);
        lt2.seedFees(address(this), 100 ether, 50 ether, 25 ether);
        CollectParam memory part = _full(to2);
        part.long0FeesDesired = 40 ether;
        part.long1FeesDesired = 10 ether;
        part.shortFeesDesired = 0;
        (c0, c1, cs) = lt2.collect(part);
        assertEq(c0, 40 ether, "partial long0");
        assertEq(c1, 10 ether, "partial long1");
        assertEq(cs, 0, "partial short");
        assertEq(pool2.long0Bal(to2), 40 ether, "partial long0 paid");
        assertEq(pool2.long1Bal(to2), 10 ether, "partial long1 paid");
        assertEq(pool2.shortBal(to2), 0, "partial short unpaid");
        assertEq(pool2.long0Reserve(), 60 ether, "long0 reserve left");
        assertEq(pool2.shortReserve(), 25 ether, "short reserve untouched");
        (b0, b1, bs) = lt2.getFeesOf(address(this));
        assertEq(b0, 60 ether, "long0 left");
        assertEq(b1, 40 ether, "long1 left");
        assertEq(bs, 25 ether, "short left");
        assertTrue(lt2.burned(address(this)), "partial burn flag");
        console2.log("partial long0 left");
        console2.log(b0);
    }

    function _full(address to) internal pure returns (CollectParam memory) {
        return CollectParam({
            token0: address(0xA0),
            token1: address(0xA1),
            strike: 1e18,
            maturity: 2_000_000_000,
            to: to,
            long0FeesDesired: type(uint256).max,
            long1FeesDesired: type(uint256).max,
            shortFeesDesired: type(uint256).max
        });
    }
}
