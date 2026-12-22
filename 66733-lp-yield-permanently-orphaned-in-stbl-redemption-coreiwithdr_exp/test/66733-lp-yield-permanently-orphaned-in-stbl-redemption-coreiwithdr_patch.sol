// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, YieldToken, YieldDistributor, Splitter, RedemptionCore} from
    "../patch/src/test/66733-lp-yield-permanently-orphaned-in-stbl-redemption-coreiwithdr.sol";

/// Patched RedemptionCore: iWithdraw calls iClaimYield before spliter.split.
/// The control (attack succeeds on the original code) is the PoC's own
/// test_exploit_withdraw_orphans_lp_yield in the _exp.sol file.
contract Finding66733PatchTest is Test {
    uint256 constant SHARES = 10000 ether;
    uint256 constant WITHDRAW = 1000 ether;
    uint256 constant YIELD = 500 ether;

    function test_patched_exploitBlocked() public {
        // Same attack contract, same call: its own check that the yield was stranded now fails.
        Exploit e = new Exploit();
        vm.expectRevert(bytes("stranded"));
        e.run();

        // Replay the attack's steps on the same deployment, as the same LP.
        YieldDistributor dist = e.dist();
        RedemptionCore core = e.core();
        YieldToken token = e.token();
        uint256 oldNft = core.NFTID();
        dist.accrue(oldNft, YIELD);
        vm.prank(address(e));
        core.withdraw(WITHDRAW);

        assertTrue(core.NFTID() != oldNft, "pool NFT was still split");
        assertEq(dist.earned(oldNft), 0, "nothing stranded on the burned id");
        assertEq(token.balanceOf(address(dist)), 0, "distributor holds no orphaned yield");
        assertEq(token.balanceOf(address(core)), YIELD, "yield moved into the pool before the split");

        uint256 paid = core.harvest(address(e));
        assertEq(paid, YIELD, "LP harvests the full 500 YLD");
        assertEq(token.balanceOf(address(e)), YIELD, "LP balance");
        emit log_named_decimal_uint("LP harvested (YLD)", paid, 18);
    }

    function test_patched_withdrawAndHarvestStillWork() public {
        YieldToken token = new YieldToken();
        YieldDistributor dist = new YieldDistributor(token);
        Splitter spliter = new Splitter(dist);
        RedemptionCore core = new RedemptionCore(token, dist, spliter);
        core.seed(address(this), SHARES, 1);

        // Withdraw with no yield pending: the extra claim is a no-op and the split proceeds.
        core.withdraw(WITHDRAW);
        assertEq(core.totalSupply(), SHARES - WITHDRAW, "supply after first withdraw");
        assertEq(core.harvest(address(this)), 0, "nothing to harvest yet");
        (uint256 net,,) = core.userData(address(this));
        assertEq(net, SHARES - WITHDRAW, "LP shares after first withdraw");

        // Yield accrues on the new pool NFT; a second withdraw claims it before splitting.
        uint256 nft = core.NFTID();
        dist.accrue(nft, YIELD);
        core.withdraw(WITHDRAW);
        assertEq(dist.earned(nft), 0, "nothing stranded on the second burned id");
        assertEq(core.totalSupply(), SHARES - 2 * WITHDRAW, "supply after second withdraw");
        // 500e18 * 1e18 / 9000e18 rounds down, so the LP may be short by index-rounding dust.
        uint256 paid = core.harvest(address(this));
        assertApproxEqAbs(paid, YIELD, 1e4, "LP harvests the yield accrued before the split");
        assertEq(token.balanceOf(address(this)), paid, "LP balance");
        emit log_named_decimal_uint("LP harvested after second withdraw (YLD)", paid, 18);
        assertEq(token.balanceOf(address(dist)), 0, "distributor empty");
    }
}
