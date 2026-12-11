// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RecipeOrderbook.createIPOrder
// reverts with TokenDoesNotExist() when an offered token has no code, the fix Royco
// shipped (commits 8313a51e + e553f190). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/46673-successful-transfers-on-non-existent-tokens-allows-attackers.sol";

// Patch verification for finding 46673 (successful transfers on non-existent tokens).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46673-successful-transfers-on-non-existent-tokens-allows-attackers_exp.sol.
//
// Run offline: forge test --offline -vv
contract NonExistentTokenPatchTest is Test {
    uint256 constant SALT = 1;
    uint256 constant AMOUNT = 100 ether;

    function _empty() internal pure returns (RecipeOrderbook.Recipe memory) {
        return RecipeOrderbook.Recipe(new bytes32[](0), new bytes[](0));
    }

    function _one(address token, uint256 amount) internal pure returns (address[] memory t, uint256[] memory a) {
        t = new address[](1);
        t[0] = token;
        a = new uint256[](1);
        a[0] = amount;
    }

    /// Same attack, patched orderbook: the phantom order against the not-yet-deployed
    /// reward token is rejected, so the whole run is rolled back. The genuine provider's
    /// later 100e18 deposit then stays in the orderbook: there is no phantom order to fill.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        RecipeOrderbook ob = exploit.ob();
        DeterminsticTokenFactory factory = exploit.factory();
        Provider provider = exploit.provider();
        address rewardAddr = factory.getAddress(SALT);
        assertEq(rewardAddr.code.length, 0, "setup: reward token not deployed yet");

        vm.expectRevert(RecipeOrderbook.TokenDoesNotExist.selector);
        exploit.run();

        // Nothing was recorded: no market, no phantom order.
        assertEq(ob.numOrders(), 0, "no phantom order recorded");
        assertEq(ob.numMarkets(), 0, "run rolled back");

        // The rest of the scenario still plays out: the token is deployed and a genuine
        // provider funds a real order with 100e18.
        ob.createMarket(address(exploit.lp()), 1 days, 0.002e18, _empty(), _empty(), RecipeOrderbook.RewardStyle.Upfront);
        MockERC20 reward = MockERC20(factory.deploy(SALT));
        assertEq(address(reward), rewardAddr, "token at the predicted address");
        provider.fundRealOrder(reward, ob, 0, AMOUNT);

        // The genuine deposit is intact and only the provider's order exists.
        assertEq(reward.balanceOf(address(ob)), AMOUNT, "orderbook keeps the genuine 100e18");
        assertEq(reward.balanceOf(address(exploit)), 0, "attacker holds no reward tokens");
        assertEq(ob.numOrders(), 1, "only the genuine order exists");
    }

    /// The check fires on the attack's first step: a direct createIPOrder that offers
    /// a codeless token reverts, while the same call works once the token exists.
    function test_patched_codelessTokenRejected() public {
        RecipeOrderbook ob = new RecipeOrderbook();
        DeterminsticTokenFactory factory = new DeterminsticTokenFactory();
        ob.createMarket(address(0x1234), 1 days, 0.002e18, _empty(), _empty(), RecipeOrderbook.RewardStyle.Upfront);
        (address[] memory toks, uint256[] memory amts) = _one(factory.getAddress(SALT), AMOUNT);

        vm.expectRevert(RecipeOrderbook.TokenDoesNotExist.selector);
        ob.createIPOrder(0, 1, block.timestamp + 1 days, toks, amts);
        assertEq(ob.numOrders(), 0, "no order recorded");
    }

    /// Honest flow still works: a provider funds a real order in a deployed reward token
    /// and an LP who fills it in full is paid 100e18 minus the 0.2% frontend fee.
    function test_patched_realOrderFundsAndFills() public {
        RecipeOrderbook ob = new RecipeOrderbook();
        MockERC20 lp = new MockERC20("LP", "LP");
        DeterminsticTokenFactory factory = new DeterminsticTokenFactory();
        Provider provider = new Provider();
        ob.createMarket(address(lp), 1 days, 0.002e18, _empty(), _empty(), RecipeOrderbook.RewardStyle.Upfront);

        MockERC20 reward = MockERC20(factory.deploy(SALT));
        provider.fundRealOrder(reward, ob, 0, AMOUNT);
        assertEq(ob.numOrders(), 1, "order recorded");
        assertEq(reward.balanceOf(address(ob)), AMOUNT, "100e18 deposited");

        address user = address(0xBEEF);
        lp.mint(user, AMOUNT);
        vm.startPrank(user);
        lp.approve(address(ob), AMOUNT);
        ob.fillIPOrder(0, AMOUNT, address(0), user);
        vm.stopPrank();

        assertEq(reward.balanceOf(user), 99.8 ether, "LP paid the incentive minus the frontend fee");
        assertEq(reward.balanceOf(address(ob)), 0.2 ether, "frontend fee stays in the orderbook");
        assertEq(lp.balanceOf(address(ob)), AMOUNT, "LP tokens deposited");
    }
}
