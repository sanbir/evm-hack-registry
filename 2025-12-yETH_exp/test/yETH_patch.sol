// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./yETH_exp.sol";

// Patch test for the yETH weighted stableswap pool (Vyper 0.3.10).
// The patched runtime is built by patch/build-runtime.sh with the pool's own compiler and etched
// over the pool at the PoC's fork block. The attack is the PoC's own sequence (inherited from
// YETHExploitTest), run as one external call so that it can be expected to revert as a whole.
contract YETHPatchTest is YETHExploitTest {
    string constant PATCHED_RUNTIME = "patch/runtime/0xccd04073f4bdc4510927ea9ba350875c3c65bf81.hex";

    function _applyPatch() internal {
        vm.etch(address(POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The PoC's attack: fund, update rates, run every phase down to the final drain.
    function attack() external {
        require(msg.sender == address(this), "self only");
        _setupInitialBalances();
        _initialRateUpdate();
        _executeExploitSequence();
    }

    function _poolBalances() internal view returns (uint256[NUM_ASSETS] memory bals, uint256 total) {
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            bals[i] = IERC20(POOL.assets(i)).balanceOf(address(POOL));
            total += bals[i];
        }
    }

    function _attackerProfit() internal view returns (uint256 total) {
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            uint256 bal = IERC20(POOL.assets(i)).balanceOf(address(this));
            if (bal > INITIAL_BALANCE) total += bal - INITIAL_BALANCE;
        }
    }

    // Control: on the original code the attack drains the pool's LSD tokens.
    function test_vulnerable_drainsPoolAssets() public {
        (, uint256 poolBefore) = _poolBalances();
        this.attack();
        (, uint256 poolAfter) = _poolBalances();
        uint256 profit = _attackerProfit();
        console.log("pool LSD tokens before:", poolBefore);
        console.log("pool LSD tokens after: ", poolAfter);
        console.log("attacker profit (LSD): ", profit);
        assertLt(poolAfter, poolBefore / 1000, "pool drained");
        assertGt(profit, 2_500e18, "attacker took the pool's tokens");
    }

    // Same attack against the patched pool: the solver reverts instead of over-minting, and the
    // whole sequence reverts with it. The pool keeps every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256[NUM_ASSETS] memory before, uint256 poolBefore) = _poolBalances();
        uint256 supplyBefore = POOL.supply();
        uint256 yethSupplyBefore = YETH.totalSupply();

        vm.expectRevert();
        this.attack();

        (uint256[NUM_ASSETS] memory afterBals, uint256 poolAfter) = _poolBalances();
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            assertEq(afterBals[i], before[i], "pool balance unchanged");
        }
        assertEq(POOL.supply(), supplyBefore, "pool supply unchanged");
        assertEq(YETH.totalSupply(), yethSupplyBefore, "no yETH minted");
        assertEq(_attackerProfit(), 0, "no profit");
        console.log("pool LSD tokens kept:", poolAfter);
    }

    // Honest flow on the patched pool: a user refreshes the rates, deposits 1% of the pool's value
    // split by the target weights (every asset moves toward its weight, so the safety bands
    // pass), receives LP, and burns it again for about the same value.
    function test_patched_weightedAddRemoveStillWorks() public {
        _applyPatch();
        address user = makeAddr("honestUser");
        IPoolViews views = IPoolViews(address(POOL));
        uint256[] memory all = new uint256[](NUM_ASSETS);
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            all[i] = i;
        }
        POOL.update_rates(all);

        (, uint256 vbSum) = POOL.vb_prod_sum();
        uint256 depositValue = vbSum / 100;
        uint256[] memory amounts = new uint256[](NUM_ASSETS);
        uint256 valueIn;
        vm.startPrank(user);
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            (uint256 w,,,) = views.weight(i);
            uint256 rate = views.rate(i);
            amounts[i] = depositValue * w / rate;
            valueIn += amounts[i] * rate / 1e18;
            deal(POOL.assets(i), user, amounts[i]);
            IERC20(POOL.assets(i)).approve(address(POOL), amounts[i]);
        }
        uint256 supplyBefore = POOL.supply();
        uint256 lp = POOL.add_liquidity(amounts, 0, user);
        console.log("deposit value (ETH):", valueIn);
        console.log("LP minted:          ", lp);
        assertGt(lp, 0, "LP minted");
        assertEq(YETH.balanceOf(user), lp, "user holds the LP");
        assertGe(POOL.supply(), supplyBefore + lp, "supply grew by at least the LP");

        POOL.remove_liquidity(lp, new uint256[](NUM_ASSETS), user);
        vm.stopPrank();
        assertEq(YETH.balanceOf(user), 0, "LP burned");
        uint256 valueOut;
        for (uint256 i = 0; i < NUM_ASSETS; i++) {
            valueOut += IERC20(POOL.assets(i)).balanceOf(user) * views.rate(i) / 1e18;
        }
        console.log("withdrawn value (ETH):", valueOut);
        // A deposit that moves the pool toward its weights can earn a small bonus; within 1% either way.
        assertApproxEqRel(valueOut, valueIn, 0.01e18, "got the deposit's value back");
    }
}

interface IPoolViews {
    function rate(uint256 index) external view returns (uint256);
    function weight(uint256 index) external view returns (uint256, uint256, uint256, uint256);
}
