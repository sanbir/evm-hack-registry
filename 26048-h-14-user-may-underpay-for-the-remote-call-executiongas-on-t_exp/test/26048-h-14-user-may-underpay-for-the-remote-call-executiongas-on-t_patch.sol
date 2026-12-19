// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: RootBridgeAgent._payExecutionGas deposits
// (gasPrice + Anycall premium) * gasUsedEstimate. The Exploit is unchanged.
import "../patch/src/test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t.sol";

// Patch verification for Code4rena Maia H-14 (#26048).
// The control (the underpayment drains the shared budget on the original code) is
// test/26048-h-14-user-may-underpay-for-the-remote-call-executiongas-on-t_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract MaiaUnderpayExecGasPatchTest is Test {
    uint256 internal constant SHARED = 1 ether;

    /// Same attack as the PoC. The agent is funded only `gasPrice * gas` (150_000 gwei).
    /// The patched replenish asks for `(gasPrice + premium) * gas` (1_650_000 gwei) and
    /// reverts, so the 1 ETH seed is rolled back and nothing is taken from the budget.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        AnycallV7Config config = exp.config();
        RootBridgeAgent agent = exp.agent();
        uint256 callerBefore = address(this).balance;

        vm.expectRevert(bytes(""));
        exp.run{value: 2 ether}();

        assertEq(address(this).balance, callerBefore, "attack value returned");
        assertEq(address(exp).balance, 0, "exploit keeps nothing");
        assertEq(address(config).balance, 0, "anycall holds nothing");
        assertEq(address(agent).balance, 0, "agent keeps nothing");
        assertEq(config.executionBudget(address(agent)), 0, "shared budget not drained");
        assertEq(config.accruedFees(), 0, "no fee booked");
        assertEq(exp.depositedByAgent(), 0, "no underpayment deposited");
        assertEq(exp.chargedByAnycall(), 0, "anycall never charged");
        assertEq(exp.stolenFromShared(), 0, "no premium gap");
        assertEq(agent.lastDeposited(), 0, "deposit rolled back");
        emit log_named_uint("shared budget after reverted attack", config.executionBudget(address(agent)));
    }

    /// An honest remote call that pays gasprice + premium deposits exactly what Anycall
    /// charges, and a pre-existing 1 ETH shared budget is unchanged.
    function test_patched_fullPaymentCoversCharge() public {
        uint256 premium = 10 gwei;
        uint256 gasPrice = 1 gwei;
        uint256 initialGas = 100_000;

        AnycallV7Config config = new AnycallV7Config(premium);
        RootBridgeAgent agent = new RootBridgeAgent(config, gasPrice);
        uint256 gasUsed = agent.MIN_EXECUTION_OVERHEAD() + initialGas;
        uint256 fullCost = (gasPrice + premium) * gasUsed;

        config.depositBudget{value: SHARED}(address(agent), SHARED);
        (bool sent,) = address(agent).call{value: fullCost}("");
        assertTrue(sent, "fund full cost");

        agent.remoteEntry(initialGas);
        assertEq(agent.lastMinExecCost(), fullCost, "minExecCost includes premium");
        assertEq(agent.lastDeposited(), fullCost, "deposited full cost");
        assertEq(config.executionBudget(address(agent)), SHARED + fullCost, "budget after deposit");

        config.chargeWithExplicit(address(agent), gasUsed, gasPrice);
        assertEq(config.executionBudget(address(agent)), SHARED, "shared budget unchanged");
        assertEq(config.accruedFees(), fullCost, "fee equals the deposit");
        assertEq(address(config).balance, SHARED + fullCost, "config holds seed plus payment");

        emit log_named_uint("full cost deposited and charged", fullCost);
        emit log_named_uint("shared budget after honest charge", config.executionBudget(address(agent)));
    }
}
