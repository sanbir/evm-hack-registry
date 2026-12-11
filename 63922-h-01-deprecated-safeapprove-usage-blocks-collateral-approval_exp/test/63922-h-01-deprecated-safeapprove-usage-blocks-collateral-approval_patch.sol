// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the collateral loop of
// CollateralExecutor.executeOperation approves the pool with SafeERC20.forceApprove
// instead of the deprecated safeApprove, as the Pashov report recommends. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval.sol";

/// @dev USDT-style collateral: approve() returns nothing and reverts on a
///      non-zero -> non-zero allowance change. forceApprove must still work with it
///      (it resets the allowance to 0 and approves again).
contract ZeroFirstToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function approve(address spender, uint256 amount) external {
        require(amount == 0 || allowance[msg.sender][spender] == 0, "approve: non-zero to non-zero");
        allowance[msg.sender][spender] = amount;
    }
}

// Patch verification for finding 63922 (Hyperlend H-01, deprecated safeApprove).
// The control (the second supply reverts on the original code) is the PoC's own test,
// test/63922-h-01-deprecated-safeapprove-usage-blocks-collateral-approval_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63922PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATOKEN = address(0xA70C);
    address internal constant USER = address(0xBEEF);
    uint256 internal constant AMOUNT = 100 ether;

    /// Same run, patched executor: the second executeOperation for the same token
    /// succeeds, so the Exploit's own check that it reverted fails, the run is rolled
    /// back and nothing is recorded as bricked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = e.marker();

        vm.expectRevert(bytes("expected second collateral supply to revert (DoS)"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no bricked collateral recorded at SINK");
        assertEq(marker.totalSupply(), 0, "no marker minted");

        // The same two supplies on the Exploit's own patched executor, without the
        // Exploit's assertions: both go through and the pool escrows 200e18.
        MiniToken collateral = e.collateral();
        CollateralExecutor executor = e.executor();
        address pool = address(e.pool());
        collateral.mint(address(this), 10 * AMOUNT);
        collateral.approve(address(executor), type(uint256).max);
        CollateralAction[] memory actions = new CollateralAction[](1);
        actions[0] = CollateralAction({token: IERC20(address(collateral)), amount: AMOUNT});

        executor.executeOperation(actions);
        uint256 residual = collateral.allowance(address(executor), pool);
        assertEq(residual, type(uint256).max - AMOUNT, "non-zero residual allowance after the first supply");

        executor.executeOperation(actions); // reverted with the non-zero -> non-zero error before the fix
        emit log_named_uint("residual allowance before 2nd supply", residual);
        emit log_named_uint("escrowed after 2 supplies", collateral.balanceOf(ATOKEN));
        assertEq(collateral.balanceOf(ATOKEN), 2 * AMOUNT, "second supply escrowed");
        assertEq(collateral.balanceOf(address(executor)), 0, "executor keeps nothing");
        assertEq(collateral.allowance(address(executor), pool), type(uint256).max - AMOUNT, "allowance reset to max, then spent");
    }

    /// Honest users can keep supplying collateral: repeated calls, several actions for
    /// the same token in one call, two tokens, and a USDT-style token that rejects a
    /// non-zero -> non-zero approve.
    function test_patched_repeatedCollateralSupplyWorks() public {
        MiniToken a = new MiniToken("A", "A");
        MiniToken b = new MiniToken("B", "B");
        ZeroFirstToken z = new ZeroFirstToken();
        MockPool pool = new MockPool(ATOKEN);
        CollateralExecutor executor = new CollateralExecutor(IPool(address(pool)));

        a.mint(USER, 10 * AMOUNT);
        b.mint(USER, 10 * AMOUNT);
        z.mint(USER, 10 * AMOUNT);
        vm.startPrank(USER);
        a.approve(address(executor), type(uint256).max);
        b.approve(address(executor), type(uint256).max);
        z.approve(address(executor), type(uint256).max);

        CollateralAction[] memory actions = new CollateralAction[](4);
        actions[0] = CollateralAction({token: IERC20(address(a)), amount: AMOUNT});
        actions[1] = CollateralAction({token: IERC20(address(b)), amount: 2 * AMOUNT});
        actions[2] = CollateralAction({token: IERC20(address(a)), amount: 3 * AMOUNT}); // same token again in one call
        actions[3] = CollateralAction({token: IERC20(address(z)), amount: AMOUNT});
        executor.executeOperation(actions);
        executor.executeOperation(actions); // and again in a later call
        vm.stopPrank();

        assertEq(a.balanceOf(ATOKEN), 8 * AMOUNT, "token A: 2 x (100 + 300)");
        assertEq(b.balanceOf(ATOKEN), 4 * AMOUNT, "token B: 2 x 200");
        assertEq(z.balanceOf(ATOKEN), 2 * AMOUNT, "zero-first token: 2 x 100");
        assertEq(a.balanceOf(USER), 2 * AMOUNT, "user paid exactly what was supplied");
        assertEq(a.balanceOf(address(executor)) + b.balanceOf(address(executor)) + z.balanceOf(address(executor)), 0, "nothing stuck in the executor");
        assertEq(z.allowance(address(executor), address(pool)), type(uint256).max - AMOUNT, "zero-first token re-approved via reset");
    }
}
