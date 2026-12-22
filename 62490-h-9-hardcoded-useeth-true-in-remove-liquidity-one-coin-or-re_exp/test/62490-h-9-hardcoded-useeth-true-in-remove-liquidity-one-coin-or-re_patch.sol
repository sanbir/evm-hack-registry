// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): both Curve V2 exits in
// CurveConvex2Token._exitPool pass useEth = (TOKEN_1 == ETH_ADDRESS || TOKEN_2 == ETH_ADDRESS)
// instead of a hardcoded true, as Notional shipped in notional-v4 (commits 961d50b, 892c387).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-re.sol";

// Patch verification for finding 62490 (Notional Exponent H-9).
// The control (the WETH vault is paid in native ETH on the original code) is the PoC's own
// test, test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62490PatchTest is Test {
    uint256 internal constant AMOUNT = 10 ether;

    /// Same run, patched vault: the exit asks for WETH, so the redeem reports the full
    /// 10 WETH and the exploit's check that the depositor got nothing fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CurveConvex2Token vault = e.vault();
        WETH weth = e.weth();
        vm.deal(address(this), 2 * AMOUNT);

        vm.expectRevert(bytes("user was paid WETH"));
        e.run{value: AMOUNT}();

        // The run was rolled back: no ETH is stuck in the vault.
        assertEq(address(vault).balance, 0, "no eth stuck after the revert");
        assertEq(vault.lastAssetsWithdrawn(), 0, "nothing recorded");

        // The same deposit and redeem, done by this test, now return the depositor's WETH.
        weth.deposit{value: AMOUNT}();
        weth.approve(address(vault), AMOUNT);
        vault.deposit(AMOUNT);
        vm.expectCall(
            address(e.pool()),
            abi.encodeCall(ICurve2TokenPoolV2.remove_liquidity_one_coin, (AMOUNT, 0, 0, false, address(vault)))
        );
        uint256 got = vault.redeem();

        assertEq(got, AMOUNT, "10 WETH withdrawn");
        assertEq(vault.lastAssetsWithdrawn(), AMOUNT, "WETH delta is the full deposit");
        assertEq(weth.balanceOf(address(vault)), AMOUNT, "vault holds the 10 WETH to pay out");
        assertEq(address(vault).balance, 0, "no native ETH stuck");
        assertEq(vault.stuckEth(), 0, "stuckEth 0");
        console2.log("patched assetsWithdrawn (wei)", got);
    }

    /// Two depositors enter and exit single-sided through the patched vault: each gets back
    /// exactly what they put in, as WETH, and the pool's LP supply returns to zero.
    function test_patched_singleSidedRoundTripsReturnWeth() public {
        WETH weth = new WETH();
        OtherToken token2 = new OtherToken();
        CurveV2Pool pool = new CurveV2Pool(weth);
        CurveConvex2Token vault = new CurveConvex2Token(weth, token2, pool);
        assertTrue(vault.TOKEN_1() != vault.ETH_ADDRESS() && vault.TOKEN_2() != vault.ETH_ADDRESS(), "no native coin");

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _deposit(weth, vault, alice, 4 ether);
        _deposit(weth, vault, bob, 6 ether);
        assertEq(pool.totalLp(), 10 ether, "LP minted");
        assertEq(address(pool).balance, 10 ether, "pool holds the unwrapped ETH");

        vm.prank(alice);
        assertEq(vault.redeem(), 4 ether, "alice withdraws 4 WETH");
        vm.prank(bob);
        assertEq(vault.redeem(), 6 ether, "bob withdraws 6 WETH");

        assertEq(weth.balanceOf(address(vault)), 10 ether, "vault received 10 WETH");
        assertEq(address(vault).balance, 0, "no native ETH in the vault");
        assertEq(pool.totalLp(), 0, "all LP burned");
        assertEq(vault.shares(alice), 0, "alice shares burned");
        assertEq(vault.shares(bob), 0, "bob shares burned");
    }

    /// The proportional exit also passes useEth = false for a WETH vault.
    function test_patched_proportionalExitUsesWeth() public {
        WETH weth = new WETH();
        OtherToken token2 = new OtherToken();
        CurveV2Pool pool = new CurveV2Pool(weth);
        CurveConvex2Token vault = new CurveConvex2Token(weth, token2, pool);
        uint256[] memory minAmounts = new uint256[](2);

        vm.expectCall(
            address(pool),
            abi.encodeCall(ICurve2TokenPoolV2.remove_liquidity, (1 ether, minAmounts, false, address(vault)))
        );
        vault.unstakeAndExitPool(1 ether, minAmounts, false);
    }

    function _deposit(WETH weth, CurveConvex2Token vault, address user, uint256 amount) internal {
        vm.deal(user, amount);
        vm.startPrank(user);
        weth.deposit{value: amount}();
        weth.approve(address(vault), amount);
        vault.deposit(amount);
        vm.stopPrank();
    }
}
