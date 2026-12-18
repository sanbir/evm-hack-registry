// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.getPoolValue adds
// applyFactor(totalBorrowingFees, FLOAT_PRECISION - borrowingFeeReceiverFactor), the
// pool's slice of the borrowing fees, as GMX shipped in gmx-synthetics commit 6519d25.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/18640-h-14-pool-value-calculation-uses-wrong-portion-of-the-borrow.sol";

// Patch verification for finding 18640 (GMX getPoolValue adds the fee receiver's slice).
// The control (the LP is paid 10,300 on the original code) is the PoC's own test,
// test/18640-h-14-pool-value-calculation-uses-wrong-portion-of-the-borrow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18640PatchTest is Test {
    /// Same run, patched market: the pool value is 10,700, so the exploit's check that it
    /// got the buggy 10,300 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Market market = e.market();
        Usd token = e.token();

        vm.expectRevert(bytes("buggy value"));
        e.run();

        // Rolled back: no 10,300 underpayment happened.
        assertEq(token.balanceOf(address(this)), 0, "no underpaid withdrawal");
        assertEq(market.paid(), 0, "nothing paid");
        assertEq(market.totalSupply(), 0, "not seeded");

        // The same state the exploit builds is now priced at the fair value, and the
        // full withdrawal pays the LP the pool's 700 slice of the fees.
        market.seed(address(this));
        assertEq(market.getPoolValue(), 10_700e18, "collateral 10000 + pool slice 700");
        market.withdraw(address(this));
        assertEq(market.poolValue(), market.fairPoolValue(), "pool value is the fair value");
        assertEq(market.paid(), 10_700e18, "LP paid 10700");
        assertEq(token.balanceOf(address(this)), 10_700e18, "LP balance 10700");
        assertEq(token.balanceOf(address(market)), 300e18, "only the receiver's 300 remains");
        console2.log("patched payout");
        console2.log(market.paid());
    }

    /// The patched pool value matches the protocol's fixed accounting for other receiver
    /// factors: 0% (the pool keeps every fee), 100% (the pool keeps none) and an uneven
    /// split, and a half withdrawal is priced pro rata.
    function test_patched_poolValueAndPartialWithdrawal() public {
        Usd token = new Usd();
        Market m = new Market(token);
        m.seed(address(this));

        // 30% receiver factor: 10,000 + 700.
        assertEq(m.getPoolValue(), 10_700e18, "30 percent");

        // Storage: longTokenUsd, shortTokenUsd, borrowingFeesLong, borrowingFeesShort are
        // slots 0..3 (token is immutable), so borrowingFeeReceiverFactor is slot 4.
        bytes32 slot = bytes32(uint256(4));
        assertEq(uint256(vm.load(address(m), slot)), 3 * 10 ** 29, "slot check");

        vm.store(address(m), slot, bytes32(uint256(0)));
        assertEq(m.getPoolValue(), 11_000e18, "0 percent: all fees are the pool's");

        vm.store(address(m), slot, bytes32(uint256(10 ** 30)));
        assertEq(m.getPoolValue(), 10_000e18, "100 percent: no fees are the pool's");

        vm.store(address(m), slot, bytes32(uint256(25 * 10 ** 28)));
        assertEq(m.getPoolValue(), 10_750e18, "25 percent: 10000 + 750");

        // Back to 30%: an LP holding half the supply is paid half the fair value.
        vm.store(address(m), slot, bytes32(uint256(3 * 10 ** 29)));
        address lp2 = address(0xB0B);
        // Move half of this LP's shares to lp2 (balanceOf mapping at slot 6).
        bytes32 mine = keccak256(abi.encode(address(this), uint256(6)));
        bytes32 theirs = keccak256(abi.encode(lp2, uint256(6)));
        assertEq(uint256(vm.load(address(m), mine)), 10_000e18, "mapping slot check");
        vm.store(address(m), mine, bytes32(uint256(5_000e18)));
        vm.store(address(m), theirs, bytes32(uint256(5_000e18)));

        m.withdraw(lp2);
        assertEq(m.paid(), 5_350e18, "half of 10700");
        assertEq(token.balanceOf(lp2), 5_350e18, "lp2 paid");
    }
}
