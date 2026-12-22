// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RedemptionCore.iDeposit()
// calls iClaimYield() first when totalSupply > 0, the fix STBL shipped (commit 49b2ac2,
// verified by Cyfrin). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co.sol";

// Patch verification for finding 66732 (pending LP yield destroyed by iDeposit's merge).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66732-pending-lp-yield-permanently-destroyed-in-stbl-redemption-co_exp.sol.
//
// Run offline: forge test -vv
contract Finding66732PatchTest is Test {
    address constant LP = address(uint160(0xB0B));

    /// Same attack, patched core. Exploit.run() ends by asserting the yield was stranded;
    /// with the fix that assertion fails, so run() reverts with "stranded". The test then
    /// replays the same calls one by one and checks the existing LP is paid in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("stranded"));
        e.run();

        YieldToken token = e.token();
        YieldDistributor dist = e.dist();
        RedemptionCore core = e.core();

        // The same sequence as run(): 100 YLD accrues on pool NFT 1, then a new depositor adds 1,000 shares.
        uint256 oldNft = core.NFTID();
        dist.accrue(oldNft, 100 ether);
        assertEq(dist.pending(oldNft), 100 ether, "accrued");
        core.deposit(2, 1000 ether);

        // The deposit flushed the yield into rewardIndex before the merge burned NFT 1.
        assertEq(dist.earned(oldNft), 0, "nothing stranded on the burned id");
        assertEq(token.balanceOf(address(dist)), 0, "distributor empty");
        assertEq(token.balanceOf(address(core)), 100 ether, "core holds the yield");
        assertEq(core.rewardIndex(), 0.1e18, "index = 100 / 1000 shares");
        assertTrue(core.NFTID() != oldNft, "pool NFT merged");

        // The existing LP harvests the full 100; the new depositor, snapshotted after the flush, gets 0.
        assertEq(core.harvest(LP), 100 ether, "lp paid");
        assertEq(token.balanceOf(LP), 100 ether, "lp balance");
        assertEq(core.harvest(address(this)), 0, "new depositor takes none of the old yield");
    }

    /// Normal pool flow on the patched core: the first deposit (totalSupply == 0) skips the
    /// claim, later deposits flush yield, and every LP is paid its pro-rata share.
    function test_patched_depositsAndYieldStillWork() public {
        YieldToken token = new YieldToken();
        YieldDistributor dist = new YieldDistributor(token);
        Splitter spliter = new Splitter(dist);
        RedemptionCore core = new RedemptionCore(token, dist, spliter);
        address alice = address(0xA11CE);
        address bob = address(0xB0B0);

        // First deposit into an empty pool: no claim, no division by zero.
        vm.prank(alice);
        core.deposit(1, 1000 ether);
        assertEq(core.totalSupply(), 1000 ether, "supply after first deposit");
        assertEq(core.rewardIndex(), 0, "no yield yet");
        uint256 poolNft = core.NFTID();

        // 60 YLD accrues; Bob joins with 500 shares. Alice owns all of it.
        dist.accrue(poolNft, 60 ether);
        vm.prank(bob);
        core.deposit(3, 500 ether);
        assertEq(dist.earned(poolNft), 0, "first flush: nothing stranded");

        // 30 YLD accrues on the merged NFT; a third deposit flushes it pro rata (2:1).
        uint256 merged = core.NFTID();
        dist.accrue(merged, 30 ether);
        core.deposit(4, 1500 ether);
        assertEq(dist.earned(merged), 0, "second flush: nothing stranded");
        assertEq(token.balanceOf(address(dist)), 0, "distributor empty");

        assertEq(core.harvest(alice), 80 ether, "alice: 60 + 20");
        assertEq(core.harvest(bob), 10 ether, "bob: 10");
        assertEq(core.harvest(address(this)), 0, "late depositor: none of the earlier yield");
        assertEq(token.balanceOf(address(core)), 0, "all yield paid out");
    }
}
