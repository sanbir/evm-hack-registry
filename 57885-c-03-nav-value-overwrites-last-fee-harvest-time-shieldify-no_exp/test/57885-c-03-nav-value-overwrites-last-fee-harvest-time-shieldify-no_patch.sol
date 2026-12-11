// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultStore's
// LAST_HARVEST_PERFORMANCE_FEE_TIME is keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME")),
// the identifier Shieldify recommends, instead of the NAV id. Everything else is
// byte-for-byte the vulnerable file (apart from two comments), including the Exploit
// and the run it performs.
import "../patch/src/test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.sol";

// Patch verification for finding 57885 (Harmonix VaultStore: the NAV write overwrites
// the last performance-fee harvest time).
// The control (the fee is skipped on the original code) is the PoC's own test,
// test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57885PatchTest is Test {
    /// Same run, patched VaultStore: the harvest-time key no longer equals the NAV key,
    /// so the exploit's first check (that the keys collide) fails. The same state write
    /// then keeps the timestamp and the harvest pays the 100 ether fee.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Fund fund = e.fund();
        FeeToken token = e.token();
        assertTrue(fund._timeKey() != fund._navKey(), "keys differ");

        vm.expectRevert(bytes("keys collide"));
        e.run();

        // The run was rolled back: nothing written, nothing skipped.
        assertEq(e.slotAfter(), 0, "no slot read recorded");
        assertFalse(e.harvestReverted(), "no reverted harvest recorded");
        assertEq(e.skipped(), 0, "nothing skipped");

        // The state write the exploit makes no longer clobbers the timestamp ...
        fund.setVaultState(fund.NAV_VALUE(), 0);
        assertEq(fund.store(fund._timeKey()), 0, "timestamp preserved");
        assertEq(fund.store(fund._navKey()), 1_000_000 ether, "NAV stored in its own slot");

        // ... so the harvest that reverted on the original code pays the fee to the dao.
        uint256 paid = fund.harvestPerformanceFee();
        assertEq(paid, 100 ether, "fee paid");
        assertEq(fund.feesCollected(), 100 ether, "feesCollected");
        assertEq(token.balanceOf(address(fund)), 0, "fund paid out");
        assertEq(token.balanceOf(address(e)), 100 ether, "dao (the exploit's address) received 100");
        console2.log("patched: fee collected after setVaultState");
        console2.log(fund.feesCollected());
    }

    /// The patched store still keeps both values and the harvest interval still works:
    /// a fresh harvest time blocks an early harvest, one interval later it pays.
    function test_patched_navAndHarvestTimeStoredSeparately() public {
        FeeToken token = new FeeToken();
        Fund fund = new Fund(token, address(this), false); // the PoC's configuration
        token.mint(address(fund), 200 ether);

        vm.warp(1_000);
        fund.setVaultState(5_000 ether, 900);
        assertEq(fund.store(fund._timeKey()), 900, "harvest time");
        assertEq(fund.store(fund._navKey()), 5_000 ether, "NAV");
        assertEq(fund.harvestPerformanceFee(), 100 ether, "due harvest pays");

        // Harvest just happened at block.timestamp: the next one must wait INTERVAL.
        fund.setVaultState(6_000 ether, block.timestamp);
        assertEq(fund.store(fund._timeKey()), 1_000, "new harvest time kept, not the NAV");
        assertEq(fund.store(fund._navKey()), 6_000 ether, "new NAV");
        vm.expectRevert(bytes("HARVEST_TOO_SOON"));
        fund.harvestPerformanceFee();

        vm.warp(1_000 + fund.INTERVAL());
        assertEq(fund.harvestPerformanceFee(), 100 ether, "pays after the interval");
        assertEq(token.balanceOf(address(this)), 200 ether, "dao received both fees");

        // The patched id equals the control's fixed id, so both configurations agree.
        Fund control = new Fund(token, address(this), true);
        assertEq(control._timeKey(), fund._timeKey(), "same key as the control");
    }
}
