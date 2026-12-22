// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    Asset,
    Exploit,
    Master,
    UserVault
} from "../patch/src/test/62252-insufficient-fee-validation-leading-to-user-contract-state-l.sol";

/// Patched Master: liquidate() now refunds unless msg.value covers enough_fee + TON_reserve.
/// The control (attack succeeds on the original Master) is the PoC's own
/// test_exploit_short_fee_locks_withdraw in 62252-..._exp.sol.
contract Finding62252PatchTest is Test {
    uint256 constant N = 100 ether;
    address constant OWNER = address(0xA11CE);

    /// Same exploit contract, same 0.51 ether call. The patched fee check sends the value back
    /// before touching the user vault; the exploit cannot take ETH, so its run() reverts whole.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UserVault user = e.user();
        Asset token = e.token();
        // The depositor's balance that the attack used to freeze.
        token.mint(address(user), N);

        vm.expectRevert(bytes(""));
        e.run{value: 0.51 ether}();

        assertEq(user.state(), 0, "user vault not locked");
        assertEq(address(e.master()).balance, 0, "master kept no fee");

        user.withdraw(N);
        assertEq(token.balanceOf(OWNER), N, "owner withdrew 100e18");
        assertEq(token.balanceOf(address(user)), 0, "nothing stuck");
        emit log_named_uint("state after 0.51 ether liquidate", user.state());
        emit log_named_uint("owner withdrew", token.balanceOf(OWNER));
    }

    /// An honest liquidator that underpays (0.51 ether) is refunded and the user stays free.
    function test_patched_shortFeeRefundedUserStaysFree() public {
        (Asset token, UserVault user, Master master) = _deploy();
        token.mint(address(user), N);
        address liquidator = makeAddr("liquidator");
        vm.deal(liquidator, 1 ether);

        vm.prank(liquidator);
        master.liquidate{value: 0.51 ether}();

        assertEq(liquidator.balance, 1 ether, "0.51 ether refunded");
        assertEq(user.state(), 0, "state untouched");
        user.withdraw(N);
        assertEq(token.balanceOf(OWNER), N, "withdraw pays");
    }

    /// A liquidation that pays enough_fee + TON_reserve (0.52 ether) locks and completes:
    /// state goes 0 -> 1 -> 0 and the user can still withdraw afterwards.
    function test_patched_fullFeeLiquidationCompletes() public {
        (Asset token, UserVault user, Master master) = _deploy();
        token.mint(address(user), N);
        address liquidator = makeAddr("liquidator");
        vm.deal(liquidator, 1 ether);

        vm.prank(liquidator);
        master.liquidate{value: 0.52 ether}();

        assertEq(user.state(), 0, "liquidation completed");
        assertEq(address(master).balance, 0.52 ether, "fee kept by master");
        user.withdraw(N);
        assertEq(token.balanceOf(OWNER), N, "withdraw pays");
    }

    function _deploy() internal returns (Asset token, UserVault user, Master master) {
        token = new Asset();
        user = new UserVault(token, OWNER);
        master = new Master(user);
    }
}
