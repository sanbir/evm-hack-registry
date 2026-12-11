// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperVault.deposit credits the
// strategy's cost-basis state to `receiver` instead of `msg.sender`, the fix Superform
// shipped in v2-periphery commit fadd7ac. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import {
    Exploit,
    SuperVault,
    SuperVaultStrategy,
    MiniToken,
    Depositor
} from "../patch/src/test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin.sol";

// Patch verification for finding 63077 (deposit state keyed to the controller while the
// shares go to the receiver). The control (the deposit is locked on the original code) is
// the PoC's own test, test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin_exp.sol.
//
// Run offline: forge test --offline -vv
contract SuperformControllerReceiverPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    uint256 internal constant DEPOSIT = 100_000_000; // 100 USDC (6 decimals)

    /// Same run, patched vault: the receiver now holds both the shares and the cost-basis
    /// state, so its redeem succeeds and the run's "receiver redeem must revert" check fails.
    /// Then the same calls step by step: the 100 USDC comes back out of the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("receiver redeem unexpectedly succeeded"));
        e.run();

        // The run was rolled back: nothing was recorded as locked, no marker was deployed.
        assertEq(e.lockedAssets(), 0, "nothing locked");
        assertEq(e.markerAddr(), address(0), "no LOCKED-USDC marker");
        assertEq(vm.computeCreateAddress(address(e), 5).code.length, 0, "marker never deployed");

        // The same sequence as run(): a Depositor contract deposits 100 USDC naming another
        // account (this test) as receiver, then the receiver redeems.
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        SuperVaultStrategy strategy = new SuperVaultStrategy();
        SuperVault vault = new SuperVault(usdc, strategy);
        strategy.initialize(address(vault));
        Depositor depositor = new Depositor();
        usdc.mint(address(depositor), DEPOSIT);
        depositor.deposit(vault, usdc, DEPOSIT, address(this));

        // Shares and state now sit with the same account.
        assertEq(vault.balanceOf(address(this)), DEPOSIT, "receiver holds the shares");
        (uint256 recvShares, uint256 recvCost) = strategy.getState(address(this));
        assertEq(recvShares, DEPOSIT, "receiver holds the cost-basis shares");
        assertEq(recvCost, DEPOSIT, "receiver holds the cost basis");
        (uint256 ctrlShares,) = strategy.getState(address(depositor));
        assertEq(ctrlShares, 0, "controller gets no state");

        // The controller, who holds no shares, still cannot redeem.
        vm.expectRevert(SuperVault.NoSharesToRedeem.selector);
        depositor.tryRedeem(vault, DEPOSIT);

        // The receiver redeems the full deposit: nothing stays locked in the vault.
        uint256 assets = vault.redeem(DEPOSIT, address(this), address(this));
        assertEq(assets, DEPOSIT, "redeem pays 100 USDC");
        assertEq(usdc.balanceOf(address(this)), DEPOSIT, "receiver got the 100 USDC");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault holds nothing locked");
        assertEq(vault.balanceOf(address(this)), 0, "shares burned");
        (recvShares, recvCost) = strategy.getState(address(this));
        assertEq(recvShares, 0, "state consumed");
        assertEq(recvCost, 0, "cost basis consumed");
        console2.log("receiver redeemed (USDC, 6 decimals)", assets);
    }

    /// Ordinary deposits (receiver == msg.sender) work as before, deposits for another
    /// account accumulate on that account, and partial redeems consume the cost basis
    /// proportionally.
    function test_patched_depositAndRedeemStillWork() public {
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        SuperVaultStrategy strategy = new SuperVaultStrategy();
        SuperVault vault = new SuperVault(usdc, strategy);
        strategy.initialize(address(vault));

        // ALICE deposits 100 for herself and 50 for BOB; BOB deposits 30 for himself.
        usdc.mint(ALICE, 150_000_000);
        usdc.mint(BOB, 30_000_000);
        vm.startPrank(ALICE);
        usdc.approve(address(vault), 150_000_000);
        vault.deposit(DEPOSIT, ALICE);
        vault.deposit(50_000_000, BOB);
        vm.stopPrank();
        vm.startPrank(BOB);
        usdc.approve(address(vault), 30_000_000);
        vault.deposit(30_000_000, BOB);
        vm.stopPrank();

        (uint256 aShares, uint256 aCost) = strategy.getState(ALICE);
        (uint256 bShares, uint256 bCost) = strategy.getState(BOB);
        assertEq(aShares, DEPOSIT, "ALICE state = her own deposit only");
        assertEq(aCost, DEPOSIT, "ALICE cost basis");
        assertEq(bShares, 80_000_000, "BOB state = 50 gifted + 30 own");
        assertEq(bCost, 80_000_000, "BOB cost basis");
        assertEq(vault.balanceOf(ALICE), aShares, "ALICE shares match her state");
        assertEq(vault.balanceOf(BOB), bShares, "BOB shares match his state");

        // BOB redeems half, then the rest; ALICE redeems everything.
        vm.startPrank(BOB);
        assertEq(vault.redeem(40_000_000, BOB, BOB), 40_000_000, "BOB half");
        (bShares, bCost) = strategy.getState(BOB);
        assertEq(bShares, 40_000_000, "half the state left");
        assertEq(bCost, 40_000_000, "half the cost basis left");
        vault.redeem(40_000_000, BOB, BOB);
        vm.stopPrank();
        vm.prank(ALICE);
        vault.redeem(DEPOSIT, ALICE, ALICE);

        assertEq(usdc.balanceOf(ALICE), DEPOSIT, "ALICE: 150 in, 50 gifted to BOB, her 100 back");
        assertEq(usdc.balanceOf(BOB), 80_000_000, "BOB: 50 gifted + 30 own back");
        assertEq(usdc.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.totalSupply(), 0, "all shares burned");
    }
}
