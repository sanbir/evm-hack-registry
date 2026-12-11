// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MoneyMarketHookVuln.handleRepay
// reads the position's actual debt shares and pulls only debtShareToAmtCurrent(min(requested,
// actual)), the fix INIT Capital shipped in its deployed MoneyMarketHook._handleRepay.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.sol";

// Patch verification for finding 29591 (INIT Capital H-03, MoneyMarketHook repay over-pull).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract HandleRepayPatchTest is Test {
    uint256 constant DEBT = 1000e18;

    function _deploy()
        internal
        returns (MockToken token, MockLendingPool pool, InitCoreVuln core, MoneyMarketHookVuln hook)
    {
        token = new MockToken();
        pool = new MockLendingPool(token);
        core = new InitCoreVuln(pool);
        hook = new MoneyMarketHookVuln(core, pool);
    }

    /// Same Exploit, same run(): after the front-running liquidation the patched hook pulls
    /// nothing, so the Exploit's own harm check ("tokens stuck in hook") fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.token();
        MoneyMarketHookVuln hook = exploit.hook();

        vm.expectRevert(bytes("harm not demonstrated: tokens not stuck in hook"));
        exploit.run();

        assertEq(token.balanceOf(address(hook)), 0, "nothing stuck in the hook");
        assertEq(token.balanceOf(address(exploit.pool())), 0, "pool took nothing");
    }

    /// The exact attack sequence, without the Exploit's require: the user keeps all 1000
    /// tokens after a front-running liquidation, and the hook holds nothing.
    function test_patched_liquidatedRepayPullsNothing() public {
        (MockToken token, MockLendingPool pool,, MoneyMarketHookVuln hook) = _deploy();
        uint256 posId = 1;
        pool.setDebtShares(posId, DEBT);
        token.mint(address(this), DEBT);
        token.approve(address(hook), DEBT);

        pool.liquidate(posId); // the liquidator front-runs and zeros the debt

        hook.handleRepay(posId, MoneyMarketHookVuln.RepayParams({pool: address(pool), shares: DEBT}));

        assertEq(token.balanceOf(address(this)), DEBT, "user keeps all 1000 tokens");
        assertEq(token.balanceOf(address(hook)), 0, "nothing stuck in the hook");
        assertEq(pool.getPosDebtShares(posId), 0, "debt stays zero");
    }

    /// Honest full repay still works: the whole debt is pulled and forwarded to the pool.
    function test_patched_fullRepayConsumesAll() public {
        (MockToken token, MockLendingPool pool,, MoneyMarketHookVuln hook) = _deploy();
        uint256 posId = 1;
        pool.setDebtShares(posId, DEBT);
        token.mint(address(this), DEBT);
        token.approve(address(hook), DEBT);

        hook.handleRepay(posId, MoneyMarketHookVuln.RepayParams({pool: address(pool), shares: DEBT}));

        assertEq(pool.getPosDebtShares(posId), 0, "debt fully repaid");
        assertEq(token.balanceOf(address(pool)), DEBT, "pool received the full amount");
        assertEq(token.balanceOf(address(hook)), 0, "no surplus in the hook");
        assertEq(token.balanceOf(address(this)), 0, "user paid the full debt");
    }

    /// Partial repay and over-requested repay: the hook pulls exactly what InitCore uses.
    function test_patched_partialAndOverRequestedRepay() public {
        (MockToken token, MockLendingPool pool,, MoneyMarketHookVuln hook) = _deploy();
        uint256 posId = 1;
        pool.setDebtShares(posId, DEBT);
        token.mint(address(this), 2 * DEBT);
        token.approve(address(hook), type(uint256).max);

        // Partial: 400 of 1000 shares.
        hook.handleRepay(posId, MoneyMarketHookVuln.RepayParams({pool: address(pool), shares: 400e18}));
        assertEq(pool.getPosDebtShares(posId), 600e18, "600 shares left");
        assertEq(token.balanceOf(address(pool)), 400e18, "pool got 400");
        assertEq(token.balanceOf(address(hook)), 0, "hook empty after partial repay");

        // Over-request: ask for 1000 shares when only 600 remain -> only 600 pulled.
        hook.handleRepay(posId, MoneyMarketHookVuln.RepayParams({pool: address(pool), shares: DEBT}));
        assertEq(pool.getPosDebtShares(posId), 0, "debt cleared");
        assertEq(token.balanceOf(address(pool)), DEBT, "pool got 1000 in total");
        assertEq(token.balanceOf(address(hook)), 0, "hook empty after over-request");
        assertEq(token.balanceOf(address(this)), DEBT, "user keeps the 1000 not needed");
    }
}
