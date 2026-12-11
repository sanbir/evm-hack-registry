// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Treasury.settleProjectOwnerFunds
// scales users.amount by 10**usdt.decimals() before posting and transferring it, as Zokyo
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/37616-missing-decimals-conversion-in-settleprojectownerfunds-zokyo.sol";

// Patch verification for finding 37616 (settleProjectOwnerFunds pays users.amount unscaled).
// The control (the owner is underpaid on the original code) is the PoC's own test,
// test/37616-missing-decimals-conversion-in-settleprojectownerfunds-zokyo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37616PatchTest is Test {
    /// Same run, patched treasury: the owner is paid the full 1000000000 raw units, so the
    /// exploit's check that only 1000 were paid fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDT usdt = e.usdt();
        Treasury treasury = e.treasury();
        address projectOwner = address(e.projectOwner());

        vm.expectRevert(bytes("paid"));
        e.run();

        // Rolled back: no underpayment was booked, nothing was stranded.
        assertEq(usdt.balanceOf(projectOwner), 0, "owner not short-paid");
        assertEq(usdt.balanceOf(address(treasury)), 0, "no shortfall stranded");
        assertEq(treasury.fundsWithdrawn(1, false), 0, "no unscaled withdrawal posted");

        // The same state the exploit builds, settled on the patched treasury: full payment.
        usdt.mint(address(treasury), 1_000_000_000);
        treasury.fundProject(1, 1_000_000_000);
        Whitelist memory users = Whitelist({
            userAddress: projectOwner,
            projectId: 1,
            amount: 1000,
            inETH: false,
            platformFee: 0
        });
        vm.prank(address(e)); // the Exploit deployed the treasury, so it is the owner
        treasury.settleProjectOwnerFunds(users);

        assertEq(usdt.balanceOf(projectOwner), 1_000_000_000, "owner paid 1000 * 10**6");
        assertEq(usdt.balanceOf(address(treasury)), 0, "treasury emptied");
        assertEq(treasury.projectTotalCollectedInUSDT(1), 0, "collected cleared");
        assertEq(treasury.fundsWithdrawn(1, false), 1_000_000_000, "withdrawal posted in raw units");
        console2.log("patched payout (raw USDT units)");
        console2.log(usdt.balanceOf(projectOwner));
    }

    /// The patched settlement scales every amount by the token's decimals, splits a project's
    /// collection across two settlements correctly, and keeps the owner and collected checks.
    function test_patched_settlementScalesAndKeepsChecks() public {
        MockUSDT usdt = new MockUSDT();
        ProjectOwner a = new ProjectOwner();
        ProjectOwner b = new ProjectOwner();
        Treasury treasury = new Treasury(address(usdt));
        usdt.mint(address(treasury), 1_000_000_000);
        treasury.fundProject(7, 1_000_000_000);

        treasury.settleProjectOwnerFunds(
            Whitelist({userAddress: address(a), projectId: 7, amount: 400, inETH: false, platformFee: 0})
        );
        assertEq(usdt.balanceOf(address(a)), 400_000_000, "400 USDT in raw units");
        assertEq(treasury.projectTotalCollectedInUSDT(7), 600_000_000, "600 USDT left collected");

        // More than what is left (601 USDT) is rejected by the collected check.
        vm.expectRevert(bytes("collected"));
        treasury.settleProjectOwnerFunds(
            Whitelist({userAddress: address(b), projectId: 7, amount: 601, inETH: false, platformFee: 0})
        );

        treasury.settleProjectOwnerFunds(
            Whitelist({userAddress: address(b), projectId: 7, amount: 600, inETH: false, platformFee: 0})
        );
        assertEq(usdt.balanceOf(address(b)), 600_000_000, "600 USDT in raw units");
        assertEq(usdt.balanceOf(address(treasury)), 0, "treasury emptied");
        assertEq(treasury.fundsWithdrawn(7, false), 1_000_000_000, "withdrawn posted in raw units");

        // Still owner-gated.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("!Owner"));
        treasury.settleProjectOwnerFunds(
            Whitelist({userAddress: address(b), projectId: 7, amount: 0, inETH: false, platformFee: 0})
        );
    }
}
