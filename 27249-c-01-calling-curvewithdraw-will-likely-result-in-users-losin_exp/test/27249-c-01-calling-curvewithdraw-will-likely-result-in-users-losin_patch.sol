// SPDX-License-Identifier: MIT
pragma solidity 0.8.18;

import {Test} from "forge-std/Test.sol";
// Patched copy of the PoC's contracts (patch/fix.diff): Curve.withdraw wraps native
// ETH from remove_liquidity into WETH, the body Pino shipped in commit 976b1df4.
// Everything else is the vulnerable file, including Exploit and the attack it runs.
import "../patch/src/test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin.sol";

// Patch verification for Pashov C-01 (Curve.withdraw strands native ETH).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin_exp.sol.
//
// Run offline: forge test --offline -vv
contract PinoCurveWithdrawPatchTest is Test {
    uint256 internal constant ONE_ETH = 1 ether;

    /// Same attack, patched router: withdraw wraps the pool's ETH, unwrapWETH9 pays
    /// the victim, and run() reverts on its own "victim recovered nothing" check.
    function test_patched_exploitBlocked() public {
        Victim victim = new Victim();
        vm.deal(address(victim), ONE_ETH);
        Exploit exploit = new Exploit(address(victim));

        assertEq(address(victim).balance, ONE_ETH, "victim pre-funded with 1 ETH");

        vm.expectRevert(bytes("victim unexpectedly recovered ETH"));
        exploit.run();

        // The call reverted, so the deposit is undone and the owner took nothing.
        assertEq(address(victim).balance, ONE_ETH, "victim still holds the 1 ETH");
        assertEq(address(exploit).balance, 0, "owner captured nothing");
        assertEq(exploit.strandedCaptured(), 0, "capture was rolled back");
        assertEq(address(exploit.router()).balance, 0, "router holds no stranded ETH");
        assertEq(exploit.weth().balanceOf(address(exploit.router())), 0, "router holds no WETH");
        assertEq(exploit.pool().balanceOf(address(exploit.router())), 0, "LP position rolled back");
    }

    /// Honest withdraw: the 1 ETH that comes back is wrapped, the user unwraps it,
    /// and ETH that was already on the router (a fee) stays native for the owner.
    function test_patched_withdrawWrapsEthAndUserRecovers() public {
        MockWETH9 weth = new MockWETH9();
        MockERC20 steth = new MockERC20("Staked ETH", "stETH");
        MockCurveEthPool pool = new MockCurveEthPool(steth);
        Curve router = new Curve(address(0xDEAD), address(weth));

        vm.deal(address(router), 0.5 ether);

        address user = makeAddr("user");
        vm.deal(user, ONE_ETH);
        uint256[2] memory amounts = [ONE_ETH, uint256(0)];
        vm.prank(user);
        router.deposit{value: ONE_ETH}(amounts, 0, ICurvePool(address(pool)), 0);
        assertEq(user.balance, 0, "user spent the 1 ETH");
        assertEq(pool.balanceOf(address(router)), ONE_ETH, "router holds the LP");

        uint256[2] memory minAmounts = [uint256(0), uint256(0)];
        vm.prank(user);
        router.withdraw(ONE_ETH, minAmounts, ICurvePool(address(pool)));

        assertEq(weth.balanceOf(address(router)), ONE_ETH, "withdraw wrapped the 1 ETH from the pool");
        assertEq(address(router).balance, 0.5 ether, "pre-existing fee ETH was not wrapped");
        assertEq(pool.balanceOf(address(router)), 0, "LP burned");

        vm.prank(user);
        router.unwrapWETH9(user);
        assertEq(user.balance, ONE_ETH, "user recovered the full 1 ETH");
        assertEq(weth.balanceOf(address(router)), 0, "WETH fully unwrapped");
        assertEq(address(router).balance, 0.5 ether, "fee ETH still on the router");

        address feeSink = makeAddr("feeSink");
        router.withdrawAdmin(feeSink);
        assertEq(feeSink.balance, 0.5 ether, "owner still withdraws the fee");
        assertEq(address(router).balance, 0, "router empty after the fee withdrawal");
    }

    /// A pool coin that comes back as an ERC20 is not wrapped and stays sweepable.
    function test_patched_erc20WithdrawRemainsSweepable() public {
        MockWETH9 weth = new MockWETH9();
        MockERC20 steth = new MockERC20("Staked ETH", "stETH");
        MockCurveEthPool pool = new MockCurveEthPool(steth);
        Curve router = new Curve(address(0xDEAD), address(weth));

        steth.mint(address(router), ONE_ETH);
        address[] memory spenders = new address[](1);
        spenders[0] = address(pool);
        router.approveToken(IERC20(address(steth)), spenders);

        uint256[2] memory amounts = [uint256(0), ONE_ETH];
        router.deposit(amounts, 0, ICurvePool(address(pool)), 0);
        assertEq(pool.balanceOf(address(router)), ONE_ETH, "LP minted for the stETH deposit");

        uint256[2] memory minAmounts = [uint256(0), uint256(0)];
        router.withdraw(ONE_ETH, minAmounts, ICurvePool(address(pool)));

        assertEq(address(router).balance, 0, "no native ETH on a token-only withdraw");
        assertEq(weth.balanceOf(address(router)), 0, "token-only withdraw wrapped nothing");
        assertEq(steth.balanceOf(address(router)), ONE_ETH, "stETH sits on the router");

        address user = makeAddr("user");
        router.sweepToken(IERC20(address(steth)), user);
        assertEq(steth.balanceOf(user), ONE_ETH, "user sweeps the full stETH");
        assertEq(steth.balanceOf(address(router)), 0, "router holds no stETH");
    }
}
