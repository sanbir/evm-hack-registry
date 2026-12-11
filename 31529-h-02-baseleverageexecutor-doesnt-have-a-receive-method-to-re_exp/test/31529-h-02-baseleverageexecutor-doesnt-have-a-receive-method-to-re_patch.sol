// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseLeverageExecutor declares
// `receive() external payable {}`, as Tapioca shipped it. The child BaseLeverageExecutorFixed
// drops its own receive() (it now inherits it), and the leverage user (Exploit) gains a
// receive() so it can accept the ETH payout. The run() it performs is unchanged.
import {
    BaseLeverageExecutor,
    BaseLeverageExecutorFixed,
    EthTOFT,
    Exploit,
    WETH9
} from "../patch/src/test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re.sol";

// Patch verification for finding 31529 (BaseLeverageExecutor has no receive()).
// The control (the unwrap reverts and 1 ETH stays in WETH on the original code) is the PoC's
// own test, test/31529-h-02-baseleverageexecutor-doesnt-have-a-receive-method-to-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31529PatchTest is Test {
    uint256 internal constant AMOUNT = 1 ether;

    receive() external payable {}

    /// Same run, patched executor: weth.withdraw can deliver the ETH, the wrap pays the user,
    /// so the run's check that the unwrap reverted fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WETH9 weth = e.weth();
        EthTOFT toft = e.toft();
        BaseLeverageExecutor executor = e.executor();

        uint256 start = address(this).balance;
        vm.expectRevert(bytes("unwrap must revert"));
        e.run{value: AMOUNT}();

        // Nothing is stuck: WETH holds no ETH, the executor holds no WETH, the caller kept its 1 ETH.
        assertEq(address(weth).balance, 0, "no ETH stuck in WETH");
        assertEq(weth.balanceOf(address(executor)), 0, "executor holds no WETH");
        assertEq(address(this).balance, start, "1 ETH returned with the revert");
        assertFalse(e.unwrapReverted(), "no unwrap revert recorded");

        // The same flow on the same patched executor, by a caller that does not insist on the
        // revert: 1 ETH in as WETH, getAsset into the ETH tOFT, 1 ETH back to the caller.
        executor.fund{value: AMOUNT}();
        assertEq(address(weth).balance, AMOUNT, "1 ETH inside WETH");
        uint256 before = address(this).balance;
        executor.getAsset(address(toft), AMOUNT);
        assertEq(address(this).balance, before + AMOUNT, "caller receives 1 ETH");
        assertEq(address(weth).balance, 0, "WETH emptied");
        assertEq(weth.balanceOf(address(executor)), 0, "executor WETH burned");
        assertEq(address(executor).balance, 0, "executor keeps no ETH");
        console2.log("paid out of the ETH tOFT path (wei)");
        console2.log(address(this).balance - before);
    }

    /// The patched executor still unwraps only what is asked, keeps the rest as WETH, and the
    /// child executor that used to declare its own receive() inherits the base one.
    function test_patched_partialUnwrapAndChildExecutorWork() public {
        WETH9 weth = new WETH9();
        EthTOFT toft = new EthTOFT();
        BaseLeverageExecutor executor = new BaseLeverageExecutor(weth);

        executor.fund{value: 2 ether}();
        uint256 before = address(this).balance;
        executor.getAsset(address(toft), 0.5 ether);
        assertEq(address(this).balance, before + 0.5 ether, "user gets exactly 0.5 ETH");
        assertEq(weth.balanceOf(address(executor)), 1.5 ether, "1.5 WETH left on the executor");
        assertEq(address(weth).balance, 1.5 ether, "WETH still backs it");
        assertEq(address(executor).balance, 0, "no ETH left on the executor");

        // Asking for more than the executor holds still fails in WETH, as before.
        vm.expectRevert(bytes("WETH: burn"));
        executor.getAsset(address(toft), 2 ether);

        // The child executor inherits receive() and pays out the same way.
        BaseLeverageExecutorFixed child = new BaseLeverageExecutorFixed(weth);
        child.fund{value: AMOUNT}();
        before = address(this).balance;
        child.getAsset(address(toft), AMOUNT);
        assertEq(address(this).balance, before + AMOUNT, "child pays 1 ETH");
        assertEq(weth.balanceOf(address(child)), 0, "child WETH burned");
    }
}
