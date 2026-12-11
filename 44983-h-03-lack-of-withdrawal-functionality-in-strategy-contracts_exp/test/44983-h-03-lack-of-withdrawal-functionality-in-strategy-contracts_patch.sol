// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LidoStrategy gains a
// withdraw(address,address,uint256) that burns the vault's stETH and returns the same
// amount of the ETH token to the vault, as the Pashov recommendation asks. Everything
// else is byte-for-byte the vulnerable file, including DepositETH, the Exploit and run().
import "../patch/src/test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts.sol";

// Patch verification for finding 44983 (Nexus H-03: strategies have no withdrawal).
// The control (the redeem delegatecall reverts and 10 stETH is stuck on the original
// code) is the PoC's own test,
// test/44983-h-03-lack-of-withdrawal-functionality-in-strategy-contracts_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44983PatchTest is Test {
    uint256 internal constant AMOUNT = 10 ether;

    function _exec(address strategy, bytes memory data)
        internal
        pure
        returns (DepositETH.StrategyExecution[] memory out)
    {
        out = new DepositETH.StrategyExecution[](1);
        out[0] = DepositETH.StrategyExecution(strategy, data);
    }

    /// Same run, patched strategy: the redeem delegatecall now succeeds, so the exploit's
    /// check that it reverted fails and the run is rolled back. The same steps driven by
    /// the executor then show the stETH is no longer stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DepositETH vault = e.vault();
        Token eth = e.ethToken();
        Token st = e.steth();
        LidoStrategy lido = e.lido();

        vm.expectRevert(bytes("withdraw delegatecall should revert"));
        e.run();

        // Rolled back: nothing staked, nothing stuck.
        assertEq(st.balanceOf(address(vault)), 0, "no stETH stuck in the vault");
        assertEq(eth.balanceOf(address(e)), AMOUNT, "depositor still holds its 10 ETH");
        assertFalse(e.redeemReverted(), "redeem did not revert");

        // The same deposit, stake and redeem, driven by the executor (the Exploit itself).
        vm.startPrank(address(e));
        vault.deposit(AMOUNT);
        vault.executeStrategies(_exec(address(lido), abi.encodeWithSignature("stake(address,address)", address(eth), address(st))));
        assertEq(st.balanceOf(address(vault)), AMOUNT, "staked: 10 stETH on the vault");
        assertEq(eth.balanceOf(address(vault)), 0, "staked: 0 ETH on the vault");
        vault.executeStrategies(
            _exec(
                address(lido),
                abi.encodeWithSignature("withdraw(address,address,uint256)", address(eth), address(st), AMOUNT)
            )
        );
        vm.stopPrank();

        assertEq(st.balanceOf(address(vault)), 0, "stETH unwound, nothing stuck");
        assertEq(eth.balanceOf(address(vault)), AMOUNT, "vault holds the 10 ETH again");
        assertEq(st.totalSupply(), 0, "stETH burned");
        assertEq(eth.totalSupply(), AMOUNT, "ETH supply back to 10");
        assertEq(vault.shares(address(e)), AMOUNT, "depositor's 10 shares are backed by 10 ETH");
        console2.log("vault ETH after redeem", eth.balanceOf(address(vault)));
        console2.log("vault stETH after redeem", st.balanceOf(address(vault)));
    }

    /// The patched strategy still stakes as before, and withdraw unwinds a partial amount
    /// exactly, leaving the rest staked.
    function test_patched_stakeAndPartialWithdraw() public {
        Token eth = new Token("ETH");
        Token st = new Token("stETH");
        LidoStrategy lido = new LidoStrategy();
        DepositETH vault = new DepositETH(address(this), eth, st, address(lido));
        eth.mint(address(this), AMOUNT);
        eth.approve(address(vault), AMOUNT);
        vault.deposit(AMOUNT);
        assertEq(vault.shares(address(this)), AMOUNT, "shares credited 1:1");

        vault.executeStrategies(_exec(address(lido), abi.encodeWithSignature("stake(address,address)", address(eth), address(st))));
        assertEq(st.balanceOf(address(vault)), AMOUNT, "stake unchanged: 10 stETH");
        assertEq(eth.balanceOf(address(vault)), 0, "stake unchanged: ETH burned");

        vault.executeStrategies(
            _exec(
                address(lido),
                abi.encodeWithSignature("withdraw(address,address,uint256)", address(eth), address(st), 4 ether)
            )
        );
        assertEq(eth.balanceOf(address(vault)), 4 ether, "4 ETH returned to the vault");
        assertEq(st.balanceOf(address(vault)), 6 ether, "6 stETH still staked");

        // Withdrawing more than is staked reverts (stETH burn underflows) and changes nothing.
        DepositETH.StrategyExecution[] memory tooMuch = _exec(
            address(lido),
            abi.encodeWithSignature("withdraw(address,address,uint256)", address(eth), address(st), 7 ether)
        );
        vm.expectRevert(stdError.arithmeticError);
        vault.executeStrategies(tooMuch);
        assertEq(st.balanceOf(address(vault)), 6 ether, "still 6 stETH");
        assertEq(eth.balanceOf(address(vault)), 4 ether, "still 4 ETH");

        // Only the strategy executor can run strategies.
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(DepositETH.IncorrectStrategyExecutor.selector, address(0xBEEF)));
        vault.executeStrategies(tooMuch);
    }
}
