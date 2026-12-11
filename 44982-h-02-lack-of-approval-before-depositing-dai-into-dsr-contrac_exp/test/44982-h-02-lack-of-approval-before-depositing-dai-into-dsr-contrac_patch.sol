// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DSRStrategy.deposit approves
// _value DAI to sDAI before calling sDAI.deposit, as Pashov's H-02 recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac.sol";

// Patch verification for finding 44982 (DSRStrategy.deposit never approves DAI to sDAI).
// The control (deposit reverts and the DAI sticks on the original code) is the PoC's own
// test, test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44982PatchTest is Test {
    /// Same run, patched strategy: deposit(1000) succeeds, so the run's
    /// require(depositReverted) fails and nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        SDai sdai = e.sdai();
        DSRStrategy strategy = e.strategy();

        vm.expectRevert(bytes("deposit must revert"));
        e.run();

        // The run was rolled back as a whole (the mint and fund too): nothing is stuck.
        assertFalse(e.depositReverted(), "flag not set");
        assertEq(dai.balanceOf(address(strategy)), 0, "no DAI stuck");

        // The same state the run builds (1,000 DAI funded into the strategy), then deposit:
        // the DAI now becomes sDAI instead of sitting idle.
        vm.prank(address(e));
        dai.mint(address(this), 1000 ether);
        dai.approve(address(strategy), 1000 ether);
        strategy.fund(1000 ether);
        assertEq(dai.balanceOf(address(strategy)), 1000 ether, "funded");

        uint256 got = strategy.deposit(1000 ether);
        assertEq(got, 100, "quoted return");
        assertEq(dai.balanceOf(address(strategy)), 0, "DAI left the strategy");
        assertEq(dai.balanceOf(address(sdai)), 1000 ether, "sDAI holds the DAI");
        assertEq(sdai.balanceOf(address(strategy)), 1000 ether, "1000 sDAI minted");
        assertEq(dai.allowance(address(strategy), address(sdai)), 0, "approval fully spent");
        console2.log("patched: strategy sDAI after deposit(1000)");
        console2.log(sdai.balanceOf(address(strategy)));
    }

    /// The patched strategy still behaves as a deposit path: partial deposits each mint
    /// exactly their amount, approve no more than they spend, and an over-deposit still reverts.
    function test_patched_partialDepositsMintExactAmounts() public {
        Dai dai = new Dai();
        SDai sdai = new SDai(dai);
        DSRStrategy strategy = new DSRStrategy(dai, sdai);
        dai.mint(address(this), 1000 ether);
        dai.approve(address(strategy), 1000 ether);
        strategy.fund(1000 ether);

        assertEq(strategy.deposit(400 ether), 100, "first deposit");
        assertEq(sdai.balanceOf(address(strategy)), 400 ether, "400 sDAI");
        assertEq(dai.balanceOf(address(strategy)), 600 ether, "600 DAI idle");
        assertEq(dai.allowance(address(strategy), address(sdai)), 0, "no leftover allowance");

        assertEq(strategy.deposit(600 ether), 100, "second deposit");
        assertEq(sdai.balanceOf(address(strategy)), 1000 ether, "1000 sDAI");
        assertEq(dai.balanceOf(address(strategy)), 0, "all DAI deposited");

        // The approval is for _value only: depositing more DAI than the strategy holds
        // still reverts (the balance underflows in transferFrom).
        vm.expectRevert();
        strategy.deposit(1 ether);
        assertEq(sdai.balanceOf(address(strategy)), 1000 ether, "unchanged");
    }
}
