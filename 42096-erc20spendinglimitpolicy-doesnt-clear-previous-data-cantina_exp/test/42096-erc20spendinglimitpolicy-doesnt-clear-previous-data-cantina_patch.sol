// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): initializeWithMultiplexer
// clears every previously listed token's spendingLimit and alreadySpent before writing
// the new list, the fix Rhinestone shipped in PR 117. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/42096-erc20spendinglimitpolicy-doesnt-clear-previous-data-cantina.sol";

// Patch verification for finding 42096 (ERC20SpendingLimitPolicy re-init keeps old usage).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42096-erc20spendinglimitpolicy-doesnt-clear-previous-data-cantina_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42096PatchTest is Test {
    /// Same attack, patched policy: re-init clears the previous 80 USD, so the 30 USD
    /// spend succeeds and run() reverts when it still requires the stale alreadySpent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("old usage kept"));
        e.run();

        // run() reverts as a whole, so the mint and the successful spend are rolled back.
        assertEq(e.usd().balanceOf(address(e.account())), 0, "mint rolled back with the revert");
        assertEq(e.usd().balanceOf(address(e)), 0, "spender received nothing");
        assertEq(e.policy().alreadySpent(address(e.account()), address(e.usd())), 0, "no usage stored");
        assertEq(e.policy().spendingLimit(address(e.account()), address(e.usd())), 0, "no limit stored");
    }

    /// Honest re-init: previous 80 USD of usage is cleared, a 30 USD spend that the
    /// fresh 100 USD limit allows succeeds, and a token omitted from the new list
    /// loses its old limit.
    function test_patched_reinitClearsUsageAndSpendWorks() public {
        Usd usd = new Usd();
        Usd other = new Usd();
        ERC20SpendingLimitPolicy policy = new ERC20SpendingLimitPolicy();
        SmartAccount account = new SmartAccount(ISpendPolicy(address(policy)), usd);
        usd.mint(address(account), 30 ether);
        policy.seed(address(account), address(usd), 100 ether, 80 ether);
        policy.seed(address(account), address(other), 50 ether, 10 ether);

        address[] memory tokens = new address[](1);
        tokens[0] = address(usd);
        uint256[] memory limits = new uint256[](1);
        limits[0] = 100 ether;
        policy.initializeWithMultiplexer(address(account), abi.encode(tokens, limits));

        assertEq(policy.alreadySpent(address(account), address(usd)), 0, "old usage cleared");
        assertEq(policy.spendingLimit(address(account), address(usd)), 100 ether, "new limit");
        assertEq(policy.spendingLimit(address(account), address(other)), 0, "omitted token limit cleared");
        assertEq(policy.alreadySpent(address(account), address(other)), 0, "omitted token usage cleared");

        account.spend(30 ether);
        assertEq(usd.balanceOf(address(this)), 30 ether, "30 moved");
        assertEq(usd.balanceOf(address(account)), 0, "account emptied");
        assertEq(policy.alreadySpent(address(account), address(usd)), 30 ether, "new usage is 30");
        console.log("patched alreadySpent after spend", policy.alreadySpent(address(account), address(usd)));
        console.log("patched spender USD", usd.balanceOf(address(this)));
    }
}
