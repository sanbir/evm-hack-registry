// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Tranche keeps a `reserve`.
// When the first deposit arrives and Strategy already holds assets (a donation), all of
// them are moved to the reserve and excluded from totalAssets(), the fix Strata shipped
// in Accounting.calculateNAVSplit (commit f344885). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w.sol";

// Patch verification for finding 63224 (donation before the first deposit keeps
// totalSupply under MIN_SHARES, so every withdrawal reverts).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63224-mechanism-to-prevent-donation-attack-can-be-gamed-to-cause-w_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrataDonationMinSharesPatchTest is Test {
    address internal constant BOB = address(0xB0B);

    /// Same attack, patched Tranche: the donation goes to the reserve, the 1.1e18 deposit
    /// mints 1.1e18 shares instead of 1 wei, and the run's own check for the 1-wei
    /// share reverts. Replaying the same steps by hand, the victim can withdraw.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        Strategy strategy = e.strategy();
        Tranche vault = e.vault();

        vm.expectRevert(bytes("1 wei share"));
        e.run();
        assertEq(vault.totalSupply(), 0, "run rolled back");

        // The same steps, one by one, against the same patched contracts.
        // Step 1: donate 1e18 to Strategy, then deposit 1.1e18.
        asset.mint(address(this), 1 ether + 1.1 ether);
        asset.transfer(address(strategy), 1 ether);
        asset.approve(address(vault), type(uint256).max);
        vault.deposit(1.1 ether, address(this));
        assertEq(vault.reserve(), 1 ether, "donation moved to the reserve");
        assertEq(vault.totalAssets(), 1.1 ether, "tranche NAV excludes the donation");
        assertEq(vault.totalSupply(), 1.1 ether, "1:1, not 1 wei");

        // Step 2: Bob's 1M deposit mints 1M shares.
        asset.mint(address(this), 1_000_000 ether);
        vault.deposit(1_000_000 ether, BOB);
        assertEq(vault.balanceOf(BOB), 1_000_000 ether, "bob shares");
        assertGe(vault.totalSupply(), vault.MIN_SHARES(), "above MIN_SHARES");

        // Step 3: the withdrawal that reverted with MinSharesViolation now goes through.
        vm.prank(BOB);
        uint256 burned = vault.withdraw(10_000 ether, BOB, BOB);
        assertEq(burned, 10_000 ether, "shares burned");
        assertEq(asset.balanceOf(BOB), 10_000 ether, "bob got his assets out");
        assertEq(vault.balanceOf(BOB), 990_000 ether, "bob shares left");
        console2.log("bob withdrew", asset.balanceOf(BOB));
        console2.log("totalSupply after", vault.totalSupply());
    }

    /// Honest flows still work: first deposit 1:1, deposits and withdrawals price
    /// correctly, the MIN_SHARES floor still holds, and a donation made after the first
    /// deposit is the holders' gain.
    function test_patched_depositWithdrawAndMinSharesStillWork() public {
        MockERC20 asset = new MockERC20("USDe", "USDe");
        Strategy strategy = new Strategy(asset);
        Tranche vault = new Tranche(asset, strategy);
        strategy.setVault(address(vault));
        address alice = address(0xA11CE);

        // No donation: the first deposit is 1:1 and nothing goes to the reserve.
        asset.mint(alice, 100 ether);
        vm.startPrank(alice);
        asset.approve(address(vault), type(uint256).max);
        assertEq(vault.deposit(100 ether, alice), 100 ether, "first deposit 1:1");
        // The MIN_SHARES floor still holds: leaving 0.05e18 shares reverts.
        vm.expectRevert(Tranche.MinSharesViolation.selector);
        vault.withdraw(99.95 ether, alice, alice);
        vm.stopPrank();
        assertEq(vault.reserve(), 0, "no reserve without a donation");

        // A second depositor gets the same price.
        asset.mint(BOB, 50 ether);
        vm.startPrank(BOB);
        asset.approve(address(vault), type(uint256).max);
        assertEq(vault.deposit(50 ether, BOB), 50 ether, "second deposit 1:1");

        // Partial withdrawal at the same price.
        assertEq(vault.withdraw(20 ether, BOB, BOB), 20 ether, "shares burned");
        vm.stopPrank();
        assertEq(asset.balanceOf(BOB), 20 ether, "bob withdrew 20");

        // A donation after the first deposit is a gain for the holders (not the reserve).
        asset.mint(address(this), 130 ether);
        asset.transfer(address(strategy), 130 ether);
        assertEq(vault.reserve(), 0, "reserve unchanged");
        assertEq(vault.totalAssets(), 260 ether, "130 deposited + 130 donated");
        vm.prank(alice);
        assertEq(vault.withdraw(100 ether, alice, alice), 50 ether, "share price 2.0");
        assertEq(asset.balanceOf(alice), 100 ether, "alice withdrew 100");
        assertEq(vault.totalSupply(), 80 ether, "50 alice + 30 bob");
    }
}
