// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AaveV3YieldManager.withdraw
// pays out with SafeERC20.safeTransfer instead of IERC20.transfer, the fix Level shipped in
// PR 26 (https://github.com/Level-Money/contracts/pull/26). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import {Exploit, NonReturningUSDT, AaveV3YieldManager} from
    "../patch/src/test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non.sol";

/// An ERC-20 that follows the standard and returns true.
contract BoolToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// A token that reports failure by returning false without reverting.
contract FalseToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }
}

// Patch verification for finding 46585 (USDT cannot be withdrawn from AaveV3YieldManager).
// The control (the withdraw reverts and the 1000 USDT stay locked on the original code) is
// the PoC's own test, test/46585-usdt-cannot-be-withdrawn-from-aavev3yieldmanager-cantina-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46585PatchTest is Test {
    /// Same run, patched manager: withdraw(USDT, 1000e6) succeeds, so the run's check that
    /// it reverted fails. Replaying the same call outside the run pays the 1000 USDT out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NonReturningUSDT usdt = e.usdt();
        AaveV3YieldManager manager = e.manager();
        assertEq(usdt.balanceOf(address(manager)), 1000e6, "setup: manager holds 1000 USDT");

        vm.expectRevert(bytes("withdraw should revert"));
        e.run();

        // The same withdraw the run makes, from the same caller, now pays out in full.
        vm.prank(address(e));
        manager.withdraw(address(usdt), 1000e6);
        assertEq(usdt.balanceOf(address(e)), 1000e6, "withdrawer received 1000 USDT");
        assertEq(usdt.balanceOf(address(manager)), 0, "nothing left locked in the manager");
        console2.log("withdrawer USDT after patched withdraw", usdt.balanceOf(address(e)));
    }

    /// withdraw still serves every token shape correctly: partial USDT withdrawals, the
    /// balance check, a standard bool-returning token, and a token that returns false.
    function test_patched_withdrawPaysOutAndStillChecks() public {
        NonReturningUSDT usdt = new NonReturningUSDT();
        AaveV3YieldManager manager = new AaveV3YieldManager(address(usdt), address(0xA11CE), address(0xB0B));
        usdt.mint(address(manager), 1000e6);

        address alice = address(0xA1);
        address bob = address(0xB2);
        vm.prank(alice);
        manager.withdraw(address(usdt), 400e6);
        vm.prank(bob);
        manager.withdraw(address(usdt), 600e6);
        assertEq(usdt.balanceOf(alice), 400e6, "alice paid");
        assertEq(usdt.balanceOf(bob), 600e6, "bob paid");
        assertEq(usdt.balanceOf(address(manager)), 0, "manager empty");

        // The balance check is unchanged.
        vm.expectRevert(bytes("bal"));
        manager.withdraw(address(usdt), 1);

        // A standard ERC-20 that returns true keeps working.
        BoolToken usdc = new BoolToken();
        usdc.mint(address(manager), 500e6);
        vm.prank(alice);
        manager.withdraw(address(usdc), 500e6);
        assertEq(usdc.balanceOf(alice), 500e6, "bool token paid");

        // A token that returns false is still treated as a failed transfer.
        FalseToken bad = new FalseToken();
        bad.mint(address(manager), 1e6);
        vm.expectRevert(abi.encodeWithSignature("SafeERC20FailedOperation(address)", address(bad)));
        manager.withdraw(address(bad), 1e6);
    }
}
