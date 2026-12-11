// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundContract.initiateWithdrawal
// stores the 0.035% trading fee in WithdrawData, and _sharesTradingFee scales that stored
// trading fee instead of the 1% management fee, as Shieldify's H-05 recommendation asks.
// chargedTradingFee reports what _sharesTradingFee returns. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.sol";

// Patch verification for finding 57890 (Harmonix FundContract charges the management fee
// as the trading fee). The control (the overcharge happens on the original code) is the
// PoC's own test, test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57890PatchTest is Test {
    address internal constant FEE = address(0xFEE);
    uint256 internal constant SHARES = 10_000 ether;

    /// Same run, patched FundContract: the withdrawal is charged the 3.5 trading fee, so
    /// the exploit's check that 100 was charged fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FundContract fund = e.fund();
        Asset asset = e.asset();

        vm.expectRevert(bytes("charged 100"));
        e.run();

        // Rolled back: the fee receiver was not paid the 100.
        assertEq(asset.balanceOf(FEE), 0, "fee receiver unpaid");
        assertEq(e.feeGot(), 0, "no fee recorded");
        assertEq(e.charged(), 0, "no charge recorded");

        // The same steps the exploit takes, now committed: queue 10,000 shares, fund
        // 10,000 USDC, withdraw everything. The receiver gets the fair 3.5, not 100.
        fund.initiateWithdrawal(SHARES);
        asset.mint(address(fund), SHARES);
        assertEq(fund.chargedTradingFee(address(this), SHARES), 3.5 ether, "charge is the trading fee");
        fund.withdraw(SHARES);
        assertEq(asset.balanceOf(FEE), 3.5 ether, "fee receiver gets 3.5, not 100");
        assertEq(asset.balanceOf(address(this)), 9996.5 ether, "user keeps the 96.5");
        assertEq(asset.balanceOf(address(fund)), 0, "fund paid out exactly the gross");
        console2.log("patched fee charged on 10,000 shares");
        console2.log(asset.balanceOf(FEE));
        console2.log("user received");
        console2.log(asset.balanceOf(address(this)));
    }

    /// The patched fund still stores both fees and charges the trading fee pro rata:
    /// a partial withdrawal of 4,000 of 10,000 queued shares pays 1.4 to the receiver.
    function test_patched_tradingFeeChargedProRata() public {
        Asset asset = new Asset();
        FundContract fund = new FundContract(asset, FEE);

        fund.initiateWithdrawal(SHARES);
        (uint256 shares, uint256 managementFee, uint256 withdrawAmount, uint256 tradingFee) =
            fund.userWithdrawOf(address(this));
        assertEq(shares, SHARES, "shares queued");
        assertEq(managementFee, 100 ether, "management fee still stored: 1%");
        assertEq(withdrawAmount, SHARES, "gross");
        assertEq(tradingFee, 3.5 ether, "trading fee stored: 0.035%");
        assertEq(tradingFee, fund.fairTradingFee(SHARES), "stored = fair");

        asset.mint(address(fund), SHARES);
        assertEq(fund.chargedTradingFee(address(this), 4_000 ether), 1.4 ether, "pro-rata charge");
        fund.withdraw(4_000 ether);
        assertEq(asset.balanceOf(FEE), 1.4 ether, "0.035% of 4,000");
        assertEq(asset.balanceOf(address(this)), 3_998.6 ether, "4,000 minus 1.4");

        // A second withdrawer with a different size pays 0.035% of their own shares.
        address bob = address(0xB0B);
        vm.prank(bob);
        fund.initiateWithdrawal(2_000 ether);
        vm.prank(bob);
        fund.withdraw(2_000 ether);
        assertEq(asset.balanceOf(FEE), 1.4 ether + 0.7 ether, "bob paid 0.7");
        assertEq(asset.balanceOf(bob), 1_999.3 ether, "bob net");
    }
}
