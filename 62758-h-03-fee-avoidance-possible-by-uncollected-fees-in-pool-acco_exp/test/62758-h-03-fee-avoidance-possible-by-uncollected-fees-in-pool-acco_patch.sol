// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YuzuILP.redeem passes the
// redeem fee to _withdraw, which removes the gross (net payout + fee) from poolSize and
// sends the fee to feeReceiver, as in the YuzuUSD H-03 fix. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    YuzuILP,
    MiniToken,
    User
} from "../patch/src/test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco.sol";

// Patch verification for finding 62758 (YuzuILP._withdraw leaves the redeem fee in poolSize).
// The control (fee avoidance on the original code) is the PoC's own test,
// test/62758-h-03-fee-avoidance-possible-by-uncollected-fees-in-pool-acco_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62758PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant DEPOSIT = 100 ether;
    uint256 internal constant REDEEM_FEE_PPM = 100_000;
    uint256 internal constant NET = 90909090909090909090; // 100e18 - ceil(100e18 / 11)
    uint256 internal constant FEE = 9090909090909090910; // ceil(100e18 / 11)

    /// Same run, patched vault: the second redeemer gets exactly what the first got, so the
    /// exploit's check that B out-earns A fails and no escaped fee is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("no fee avoidance"));
        e.run();

        // The run was rolled back: nothing marked as escaped at the sink.
        assertEq(marker.balanceOf(SINK), 0, "no escaped fee marked");
        assertEq(e.escapedFees(), 0, "escapedFees not recorded");

        // The same scenario on the patched vault: two 100 yzUSD deposits, full redeems in sequence.
        YuzuILP vault = e.buggyVault();
        MiniToken asset = e.asset();
        User a = new User();
        User b = new User();
        asset.mint(address(a), DEPOSIT);
        asset.mint(address(b), DEPOSIT);
        uint256 sharesA = a.doDeposit(vault, asset, DEPOSIT);
        uint256 sharesB = b.doDeposit(vault, asset, DEPOSIT);

        uint256 netA = a.doRedeem(vault, sharesA);
        assertEq(vault.poolSize(), DEPOSIT, "A's gross (net + fee) left the pool");
        uint256 netB = b.doRedeem(vault, sharesB);

        assertEq(netA, NET, "A pays the full fee");
        assertEq(netB, NET, "B pays the same full fee: no windfall");
        address receiver = vault.feeReceiver();
        assertEq(receiver, address(e), "feeReceiver is the deployer");
        assertEq(asset.balanceOf(receiver), 2 * FEE, "both fees collected");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing stranded in the vault");
        assertEq(vault.poolSize(), 0, "pool empty");
        console2.log("patched net A / net B / fees collected");
        console2.log(netA);
        console2.log(netB);
        console2.log(asset.balanceOf(receiver));
    }

    /// Honest flow on the patched vault: a redeem pays the fee to feeReceiver, the share price
    /// of the remaining holders stays flat, and a new depositor gets the same shares as before.
    function test_patched_redeemCollectsFeeAndKeepsSharePrice() public {
        address feeTo = makeAddr("feeReceiver");
        MiniToken asset = new MiniToken("Yuzu USD", "yzUSD");
        vm.prank(feeTo);
        YuzuILP vault = new YuzuILP(asset, REDEEM_FEE_PPM);
        assertEq(vault.feeReceiver(), feeTo, "deployer is feeReceiver");

        User a = new User();
        User b = new User();
        User c = new User();
        asset.mint(address(a), DEPOSIT);
        asset.mint(address(b), DEPOSIT);
        asset.mint(address(c), DEPOSIT);

        uint256 sharesA = a.doDeposit(vault, asset, DEPOSIT);
        uint256 sharesB = b.doDeposit(vault, asset, DEPOSIT);
        assertEq(sharesA, DEPOSIT * 1e12, "first deposit: decimals offset 12");
        assertEq(sharesB, sharesA, "same price for the second deposit");

        uint256 previewB = vault.previewRedeem(sharesB);
        assertEq(vault.previewRedeem(sharesA), NET, "preview = net payout");

        uint256 netA = a.doRedeem(vault, sharesA);
        assertEq(netA, NET, "A receives the net payout");
        assertEq(asset.balanceOf(address(a)), NET, "A's balance");
        assertEq(asset.balanceOf(feeTo), FEE, "A's fee goes to feeReceiver");
        assertEq(vault.poolSize(), DEPOSIT, "pool holds only B's 100");
        assertEq(vault.totalSupply(), sharesB, "only B's shares left");
        assertEq(vault.previewRedeem(sharesB), previewB, "B's share price unchanged by A's redeem");

        // A new depositor after the redeem gets the same shares per asset as before.
        uint256 sharesC = c.doDeposit(vault, asset, DEPOSIT);
        assertEq(sharesC, sharesA, "no inflated share price for new depositors");

        // With a zero fee nothing is sent to feeReceiver and the payout is the full value.
        MiniToken asset2 = new MiniToken("Yuzu USD", "yzUSD");
        vm.prank(feeTo);
        YuzuILP noFee = new YuzuILP(asset2, 0);
        User d = new User();
        asset2.mint(address(d), DEPOSIT);
        uint256 sharesD = d.doDeposit(noFee, asset2, DEPOSIT);
        assertEq(d.doRedeem(noFee, sharesD), DEPOSIT, "zero fee: full payout");
        assertEq(asset2.balanceOf(feeTo), 0, "zero fee: nothing to feeReceiver");
        assertEq(noFee.poolSize(), 0, "zero fee: pool empty");
    }
}
