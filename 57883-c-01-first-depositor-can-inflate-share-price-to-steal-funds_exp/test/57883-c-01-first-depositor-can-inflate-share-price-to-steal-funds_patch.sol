// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the first deposit into
// FundContract mints MINIMUM_SHARES = 10**3 dead shares to address(0), the mitigation
// Shieldify recommended for C-01. A later deposit is priced against the balance before
// the transfer, so it can be redeemed in full. The Exploit and the attack it runs are unchanged.
import "../patch/src/test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds.sol";

// Patch verification for finding 57883 (first-depositor share inflation in FundContract).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57883-c-01-first-depositor-can-inflate-share-price-to-steal-funds_exp.sol.
//
// Run offline: forge test --offline -vv
contract FirstDepositorInflationPatchTest is Test {
    uint256 constant DONATION = 1000e18;
    uint256 constant VICTIM_DEPOSIT = 100e18;

    /// Same attack, patched FundContract: the attacker's 2-wei first deposit cannot
    /// cover the 1,000 dead shares, so run() reverts before any share exists.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        AssetToken asset = exploit.asset();
        FundContract fund = exploit.fund();
        Victim victim = exploit.victim();

        vm.expectRevert(bytes("first deposit too small"));
        exploit.run();

        // Nothing moved: the second depositor keeps its 100 assets and the attacker gained nothing.
        assertEq(asset.balanceOf(address(victim)), VICTIM_DEPOSIT, "victim keeps its deposit");
        assertEq(asset.balanceOf(address(exploit)), DONATION + 2, "attacker profit is 0");
        assertEq(asset.balanceOf(address(exploit.box())), 0, "balance contract untouched");
        assertEq(fund.totalSupply(), 0, "no shares minted");
        assertEq(exploit.attackerProfit(), 0, "no profit recorded");
        emit log_named_uint("victim assets after patched run", asset.balanceOf(address(victim)));
    }

    /// The same donation attack with a first deposit large enough to pass the new check
    /// (1,001 wei = 1 attacker share + 1,000 dead shares): the victim now receives shares
    /// and the attacker loses almost the whole donation to the dead shares.
    function test_patched_donationAttackUnprofitable() public {
        (AssetToken asset, BalanceBox box, FundContract fund) = _deploy();
        Victim victim = new Victim(address(asset), address(fund));
        asset.mint(address(this), DONATION + 1001);
        asset.mint(address(victim), VICTIM_DEPOSIT);
        uint256 start = asset.balanceOf(address(this));
        asset.approve(address(fund), type(uint256).max);

        assertEq(fund.deposit(1001, address(this)), 1, "1 share to the attacker");
        assertEq(fund.balanceOf(address(0)), 1000, "1,000 dead shares");
        assertEq(fund.totalSupply(), 1001, "supply cannot drop below the dead shares");

        asset.transfer(address(box), DONATION);
        uint256 minted = victim.deposit(VICTIM_DEPOSIT);
        assertGt(minted, 0, "second depositor receives shares");

        fund.withdraw(1);
        uint256 end = asset.balanceOf(address(this));
        assertLt(end, start, "attacker ends with less than it started with");
        assertGt(start - end, 990e18, "the donation is lost to the dead shares");
        emit log_named_uint("victim shares", minted);
        emit log_named_uint("attacker loss (wei)", start - end);
    }

    /// Honest first depositor: deposits, receives amount - 1,000 shares, and can redeem
    /// them all at a 1:1 price. Only the 1,000 wei behind the dead shares stays in the fund.
    function test_patched_firstDepositorCanDepositAndWithdraw() public {
        (AssetToken asset, BalanceBox box, FundContract fund) = _deploy();
        asset.mint(address(this), 10e18);
        asset.approve(address(fund), type(uint256).max);

        uint256 shares = fund.deposit(10e18, address(this));
        assertEq(shares, 10e18 - 1000, "shares = amount - MINIMUM_SHARES");
        assertEq(fund.pricePerShare(), 1e18, "first deposit priced 1:1");
        assertEq(fund.totalSupply(), 10e18, "dead shares count in supply");

        uint256 out = fund.withdraw(shares);
        assertEq(out, 10e18 - 1000, "redeems every share 1:1");
        assertEq(asset.balanceOf(address(this)), 10e18 - 1000, "depositor gets its assets back");
        assertEq(asset.balanceOf(address(box)), 1000, "1,000 wei backs the dead shares");
        assertEq(fund.totalSupply(), 1000, "only the dead shares remain");

        // A later deposit into that 1,000-wei vault mints and redeems 1:1.
        asset.mint(address(this), 10e18);
        uint256 again = fund.deposit(10e18, address(this));
        assertEq(again, 10e18, "later deposit mints 1:1 against the dead shares");
        assertEq(fund.withdraw(again), 10e18, "later deposit redeems in full");
    }

    /// A 1,001-wei first deposit, with no donation, does not take half of the next 100e18.
    function test_patched_smallFirstDepositDoesNotStealTheNext() public {
        (AssetToken asset,, FundContract fund) = _deploy();
        asset.mint(address(this), 1001);
        asset.approve(address(fund), type(uint256).max);
        assertEq(fund.deposit(1001, address(this)), 1, "attacker keeps 1 share");

        address next = makeAddr("next");
        asset.mint(next, 100e18);
        vm.startPrank(next);
        asset.approve(address(fund), 100e18);
        uint256 minted = fund.deposit(100e18, next);
        uint256 back = fund.withdraw(minted);
        vm.stopPrank();

        assertEq(minted, 100e18, "next depositor mints 100e18 shares");
        assertEq(back, 100e18, "next depositor redeems 100e18");
        uint256 attackerOut = fund.withdraw(1);
        assertLe(attackerOut, 1, "attacker takes at most 1 wei");
    }

    function _deploy() internal returns (AssetToken asset, BalanceBox box, FundContract fund) {
        asset = new AssetToken();
        box = new BalanceBox(address(asset));
        fund = new FundContract(address(asset), address(box));
    }
}
