// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    XocolatlLiquidationAttack,
    ATTACKER,
    ACCOUNT_LIQUIDATOR_PROXY,
    ASSETS_ACCOUNTANT,
    CBETH_RESERVE,
    WETH_RESERVE,
    CBETH,
    WETH_TOKEN,
    CBETH_RESERVE_TOKEN_ID,
    CBETH_BACKED_TOKEN_ID,
    WETH_RESERVE_TOKEN_ID
} from "./XocolatlLiquidator_exp.sol";

// Patch verification for the Xocolatl AccountLiquidator fake-HouseOfReserve exploit (Base, March 2026).
//
// The fix (patch/fix.diff): liquidateUser() requires the caller's houseOfReserve to be the house that
// AssetsAccountant registered for the reserve token ID it reports
// (assetsAccountant.houseOfReserves(reserveTokenID_) == houseOfReserve), the same registry lookup
// HouseOfCoin.mintCoin() already does. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings, immutables carried
// over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. It is etched over the AccountLiquidator implementation behind the
// ERC1967 proxy.
//
// Run offline: _shared/run_poc.sh 2026-03-XocolatlLiquidator_exp -vv

interface ILiquidator {
    function liquidateUser(address userToLiquidate, address houseOfReserve) external;
    function computeCostOfLiquidation(address user, address houseOfReserve)
        external
        view
        returns (uint256 costAmount, uint256 collateralAtPenalty);
    function backedAsset() external view returns (address);
    function houseOfCoin() external view returns (address);
}

interface IHouseOfCoinView {
    struct LiquidationParam {
        uint256 marginCallThreshold;
        uint256 liquidationThreshold;
        uint256 liquidationPricePenaltyDiscount;
        uint256 collateralPenalty;
    }

    function computeUserHealthRatio(address user, address houseOfReserve) external view returns (uint256);
    function getLiqParams() external view returns (LiquidationParam memory);
}

interface IAccountantView {
    function balanceOf(address account, uint256 id) external view returns (uint256);
    function houseOfReserves(uint256 reserveTokenID) external view returns (address);
}

interface IERC20View {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract XocolatlLiquidatorPatchTest is Test {
    uint256 private constant FORK_BLOCK = 43_801_482;
    address private constant IMPL = 0xeAB948eC7CE3f403b63787bA3884AAF43d07CA9c;
    string private constant PATCHED_RUNTIME = "patch/runtime/0xeab948ec7ce3f403b63787ba3884aaf43d07ca9c.hex";

    // First cbETH victim of the attack (also a WETH victim).
    address private constant VICTIM = 0xEA7D443EcB40E2189d674256DfF3CC32b35C1430;

    ILiquidator private constant liquidator = ILiquidator(ACCOUNT_LIQUIDATOR_PROXY);
    IAccountantView private constant accountant = IAccountantView(ASSETS_ACCOUNTANT);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", FORK_BLOCK);
        vm.label(ACCOUNT_LIQUIDATOR_PROXY, "AccountLiquidator proxy");
        vm.label(IMPL, "AccountLiquidator impl");
        vm.label(ASSETS_ACCOUNTANT, "AssetsAccountant");
        vm.label(CBETH_RESERVE, "cbETH HouseOfReserve");
        vm.label(WETH_RESERVE, "WETH HouseOfReserve");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        // The fork dump never captured AssetsAccountant.houseOfReserves (the vulnerable code never reads it).
        // Restore the two real on-chain entries at the fork block (cast storage --block 43801482; mapping slot
        // 151), the same values the Playground overlay's storageOverrides set.
        vm.store(ASSETS_ACCOUNTANT, keccak256(abi.encode(CBETH_RESERVE_TOKEN_ID, uint256(151))), bytes32(uint256(uint160(CBETH_RESERVE))));
        vm.store(ASSETS_ACCOUNTANT, keccak256(abi.encode(WETH_RESERVE_TOKEN_ID, uint256(151))), bytes32(uint256(uint160(WETH_RESERVE))));
    }

    function _runAttack() internal returns (XocolatlLiquidationAttack attack) {
        attack = new XocolatlLiquidationAttack(ATTACKER);
        vm.deal(address(attack), 0.001 ether);
        attack.execute();
    }

    /// Control: on the original code the same attack drains the reserves.
    function test_vulnerable_fakeReserveDrainsCollateral() public {
        uint256 cbBefore = IERC20View(CBETH).balanceOf(ATTACKER);
        uint256 wethBefore = IERC20View(WETH_TOKEN).balanceOf(ATTACKER);
        uint256 victimBefore = accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID);

        _runAttack();

        uint256 cbProfit = IERC20View(CBETH).balanceOf(ATTACKER) - cbBefore;
        uint256 wethProfit = IERC20View(WETH_TOKEN).balanceOf(ATTACKER) - wethBefore;
        emit log_named_decimal_uint("vulnerable: attacker cbETH profit", cbProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", wethProfit, 18);
        emit log_named_decimal_uint("vulnerable: victim cbETH collateral before", victimBefore, 18);
        emit log_named_decimal_uint(
            "vulnerable: victim cbETH collateral after", accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID), 18
        );
        assertGt(cbProfit, 3 ether, "cbETH drained");
        assertGt(wethProfit, 0.2 ether, "WETH drained");
    }

    /// The patched liquidator rejects the fake reserve: the attack reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();

        uint256 cbBefore = IERC20View(CBETH).balanceOf(ATTACKER);
        uint256 wethBefore = IERC20View(WETH_TOKEN).balanceOf(ATTACKER);
        uint256 cbVault = IERC20View(CBETH).balanceOf(CBETH_RESERVE);
        uint256 wethVault = IERC20View(WETH_TOKEN).balanceOf(WETH_RESERVE);
        uint256 victimCb = accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID);
        uint256 victimWeth = accountant.balanceOf(VICTIM, WETH_RESERVE_TOKEN_ID);

        XocolatlLiquidationAttack attack = new XocolatlLiquidationAttack(ATTACKER);
        vm.deal(address(attack), 0.001 ether);
        vm.expectRevert(abi.encodeWithSignature("AccountLiquidator_invalidInput()"));
        attack.execute();

        emit log_named_decimal_uint("patched: victim cbETH collateral", accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID), 18);
        emit log_named_decimal_uint("patched: cbETH vault balance", IERC20View(CBETH).balanceOf(CBETH_RESERVE), 18);
        emit log_named_decimal_uint("patched: WETH vault balance", IERC20View(WETH_TOKEN).balanceOf(WETH_RESERVE), 18);
        assertEq(IERC20View(CBETH).balanceOf(ATTACKER), cbBefore, "attacker gets no cbETH");
        assertEq(IERC20View(WETH_TOKEN).balanceOf(ATTACKER), wethBefore, "attacker gets no WETH");
        assertEq(IERC20View(CBETH).balanceOf(CBETH_RESERVE), cbVault, "cbETH vault intact");
        assertEq(IERC20View(WETH_TOKEN).balanceOf(WETH_RESERVE), wethVault, "WETH vault intact");
        assertEq(accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID), victimCb, "victim keeps cbETH collateral");
        assertEq(accountant.balanceOf(VICTIM, WETH_RESERVE_TOKEN_ID), victimWeth, "victim keeps WETH collateral");
    }

    /// An honest liquidation through the genuine cbETH HouseOfReserve still works after a price drop:
    /// the liquidator pays the computed cost in the backed asset, the debt is burned and the penalty
    /// collateral moves to the liquidator.
    function test_patched_honestLiquidationThroughRegisteredReserve() public {
        _applyPatch();
        assertEq(accountant.houseOfReserves(CBETH_RESERVE_TOKEN_ID), CBETH_RESERVE, "registered house");

        IHouseOfCoinView coin = IHouseOfCoinView(liquidator.houseOfCoin());
        uint256 threshold = coin.getLiqParams().liquidationThreshold;
        uint256 debtBefore = accountant.balanceOf(VICTIM, CBETH_BACKED_TOKEN_ID);
        uint256 collatBefore = accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID);
        assertGt(debtBefore, 0, "victim has debt");

        // At the fork block the genuine reserve's Pyth-based feed is stale (getLatestPrice() reverts on-chain too);
        // the attack posts a Pyth update first. Use the price the reserve reports right after that update
        // (cast call getLatestPrice --block 43801483: 42,833.55 per cbETH, 8 decimals) instead of replaying the VAA.
        uint256 price = 4_283_355_476_614;
        vm.mockCall(CBETH_RESERVE, abi.encodeWithSignature("getLatestPrice()"), abi.encode(price));
        // The fork dump never captured the genuine reserve's liquidationFactor (the attack only queried the fake
        // reserve's). Its real value at the fork block (cast call liquidationFactor --block 43801482) is 0.85e18.
        vm.mockCall(CBETH_RESERVE, abi.encodeWithSignature("liquidationFactor()"), abi.encode(uint256(0.85e18)));
        assertGt(coin.computeUserHealthRatio(VICTIM, CBETH_RESERVE), threshold, "healthy at the real price");

        // Simulate a market drop on the genuine reserve's oracle until the position is liquidatable.
        emit log_named_decimal_uint("cbETH price (8 dec)", price, 8);
        for (uint256 i; i < 64 && coin.computeUserHealthRatio(VICTIM, CBETH_RESERVE) > threshold; ++i) {
            price = (price * 9) / 10;
            vm.mockCall(CBETH_RESERVE, abi.encodeWithSignature("getLatestPrice()"), abi.encode(price));
        }
        emit log_named_decimal_uint("cbETH price after drop (8 dec)", price, 8);
        assertLe(coin.computeUserHealthRatio(VICTIM, CBETH_RESERVE), threshold, "liquidatable");

        (uint256 cost, uint256 collat) = liquidator.computeCostOfLiquidation(VICTIM, CBETH_RESERVE);
        assertGt(cost, 0, "liquidation has a real cost");
        assertGt(collat, 0, "penalty collateral");

        address keeper = makeAddr("keeper");
        address backed = liquidator.backedAsset();
        // adjust = true also raises totalSupply (the dump never captured it), so the burn has supply to burn from.
        deal(backed, keeper, cost, true);
        vm.startPrank(keeper);
        IERC20View(backed).approve(ACCOUNT_LIQUIDATOR_PROXY, cost);
        liquidator.liquidateUser(VICTIM, CBETH_RESERVE);
        vm.stopPrank();

        emit log_named_decimal_uint("honest: cost paid (backed asset)", cost, 18);
        emit log_named_decimal_uint("honest: cbETH collateral to keeper", collat, 18);
        assertEq(IERC20View(backed).balanceOf(keeper), 0, "keeper paid the cost");
        assertEq(accountant.balanceOf(keeper, CBETH_RESERVE_TOKEN_ID), collat, "keeper got the collateral");
        assertEq(accountant.balanceOf(VICTIM, CBETH_RESERVE_TOKEN_ID), collatBefore - collat, "victim collateral");
        assertEq(accountant.balanceOf(VICTIM, CBETH_BACKED_TOKEN_ID), debtBefore - cost, "victim debt burned");
    }
}
