// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): depositShares() no longer
// receives the shares before the fee logic runs. _fees_deposited() snapshots the
// strategy's balance first and only then pulls the user's shares
// (_connector_deposit), the order Balmy adopted in earn-core PR 77 / earn-periphery
// PR 133. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie.sol";

// Patch verification for finding 46434 (a direct vault-share deposit is charged the
// performance fee as if it were yield).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46434-externalfee-contract-treats-newly-deposit-vault-share-as-yie_exp.sol.
//
// Run: forge test --offline -vv
contract ExternalFeePatchTest is Test {
    /// Same run, patched strategy: the deposit is not charged, so the PoC's own
    /// require(credited == 95_000 ether) reverts and no shares reach the fee recipient.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Share shares = e.shares();
        ExternalFeeStrategy strategy = e.strategy();
        address feeRecipient = e.feeRecipient();

        vm.expectRevert(bytes("credited"));
        e.run();

        // Nothing was skimmed: the depositor still holds all 100,000 shares.
        assertEq(shares.balanceOf(feeRecipient), 0, "fee recipient got nothing");
        assertEq(shares.balanceOf(address(e)), 100_000 ether, "depositor keeps its shares");
        assertEq(shares.balanceOf(address(strategy)), 0, "strategy untouched");

        // Outside the PoC's assertions: the same deposit, made directly, is credited in full.
        vm.prank(address(e));
        shares.approve(address(strategy), 100_000 ether);
        vm.prank(address(e));
        uint256 credited = strategy.depositShares(100_000 ether);
        assertEq(credited, 100_000 ether, "full credit");
        assertEq(strategy.performanceFees(), 0, "no fee on the deposit");
        assertEq(shares.balanceOf(feeRecipient), 0, "no shares skimmed");
        assertEq(shares.balanceOf(address(strategy)), 100_000 ether, "all shares in the strategy");
        assertEq(strategy.lastBalance(), 100_000 ether, "baseline = deposit, not double-counted");
    }

    /// The fee still works on real yield: after the strategy earns 10,000 shares, the
    /// next deposit charges 5% of that yield only, never of the new deposit.
    function test_patched_feeChargedOnYieldOnly() public {
        Share shares = new Share();
        address feeRecipient = address(new FeeRecipient());
        ExternalFeeStrategy s = new ExternalFeeStrategy(shares, feeRecipient);
        shares.mint(address(this), 150_000 ether);
        shares.approve(address(s), type(uint256).max);

        // Two deposits with no yield in between: both credited in full.
        assertEq(s.depositShares(60_000 ether), 60_000 ether, "first deposit full credit");
        assertEq(s.depositShares(40_000 ether), 40_000 ether, "second deposit full credit");
        assertEq(shares.balanceOf(feeRecipient), 0, "no fee without yield");
        assertEq(s.lastBalance(), 100_000 ether, "baseline tracks deposits");

        // The strategy earns 10,000 shares of yield.
        shares.mint(address(s), 10_000 ether);

        // The next deposit: fee = 5% of the 10,000 yield = 500, not 5% of 60,000.
        s.depositShares(50_000 ether);
        assertEq(s.performanceFees(), 500 ether, "fee on yield only");
        assertEq(shares.balanceOf(feeRecipient), 500 ether, "fee recipient paid 500");
        assertEq(s.lastBalance(), 160_000 ether, "baseline = 110,000 before + 50,000 deposit");
    }
}
