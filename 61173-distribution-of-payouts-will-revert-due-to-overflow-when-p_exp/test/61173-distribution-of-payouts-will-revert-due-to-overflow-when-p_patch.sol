// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DividendManager's
// HolderStatus.calculatedPayout is a uint128 and payoutBalance() accumulates into it
// with SafeCast.toUint128, the widening Cyfrin recommended. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the claim it runs.
import "../patch/src/test/61173-distribution-of-payouts-will-revert-due-to-overflow-when-p.sol";

// Patch verification for finding 61173 (uint64 calculatedPayout overflow DoS).
// The control (the claim reverts on the original code) is the PoC's own test,
// test/61173-distribution-of-payouts-will-revert-due-to-overflow-when-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract PayoutOverflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant PAYOUT_18DEC = 20e18;

    /// Same run, patched DividendManager: the holder's 20e18 claim is recorded instead of
    /// reverting, so nothing is blocked and no marker is minted to the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        DividendManager manager = DividendManager(vm.computeCreateAddress(address(e), 1));
        MiniToken marker = MiniToken(vm.computeCreateAddress(address(e), 2));

        assertFalse(e.dosOccurred(), "claim must not revert");
        assertEq(e.blockedPayout(), 0, "nothing blocked");
        assertEq(marker.balanceOf(SINK), 0, "no blocked payout recorded at SINK");

        // The holder's full pro-rata payout (20e18 > uint64.max) is now on the books.
        uint128 calculated = manager.holderStatus(ATTACKER);
        assertEq(uint256(calculated), PAYOUT_18DEC, "holder credited the full 20e18");
        assertGt(uint256(calculated), uint256(type(uint64).max), "credited value exceeds the old uint64 cap");
    }

    /// Honest holders keep working across stablecoins: a 6-decimal payout, then several
    /// 18-decimal payouts accumulate into calculatedPayout well past the old uint64 limit,
    /// and a partial holder gets exactly its pro-rata share.
    function test_patched_payoutsAccumulateAcrossDecimals() public {
        DividendManager manager = new DividendManager();
        address holder = address(0xBEEF);

        // USDC era: $50 at 6 decimals, holder owns 100% of supply.
        manager.setup(holder, 100, 50e6, 100);
        assertEq(manager.payoutBalance(holder), 50e6, "6-dec payout");
        assertEq(uint256(manager.holderStatus(holder)), 50e6, "6-dec credited");

        // USDS era: five $50 distributions at 18 decimals.
        manager.setup(holder, 100, 50e18, 100);
        for (uint256 i; i < 5; ++i) {
            assertEq(manager.payoutBalance(holder), 50e18, "18-dec payout");
        }
        assertEq(uint256(manager.holderStatus(holder)), 50e6 + 250e18, "all payouts accumulated");

        // A holder with 25 of 100 receipt tokens gets a quarter of a $20 distribution.
        address minorHolder = address(0xCAFE);
        manager.setup(minorHolder, 25, 20e18, 100);
        assertEq(manager.payoutBalance(minorHolder), 5e18, "pro-rata share");
        assertEq(uint256(manager.holderStatus(minorHolder)), 5e18, "partial holder credited");
    }

    /// The cast is still checked: a payout beyond uint128 reverts instead of truncating.
    function test_patched_castStillChecked() public {
        DividendManager manager = new DividendManager();
        manager.setup(ATTACKER, 1, uint256(type(uint128).max) + 1, 1);
        vm.expectRevert(bytes("SafeCast: value doesn't fit in 128 bits"));
        manager.payoutBalance(ATTACKER);
    }
}
