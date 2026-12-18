// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "../interface.sol";
import {AttackContract} from "./Moonwell_exp.sol";

// Patch verification for the Moonwell wrsETH oracle incident (Base, Nov 2025).
//
// The fix (patch/fix.diff): the wrsETH ChainlinkCompositeOracle checks each multiplier
// feed before multiplying it into the price. A multiplier is an LST/ETH exchange rate,
// so anything outside [0.5, 2] reverts with "CLCOracle: Multiplier out of bounds".
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-11-Moonwell_exp --match-path test/Moonwell_patch.sol -vv

interface ICompositeOracle {
    function base() external view returns (address);
    function multiplier() external view returns (address);
    function secondMultiplier() external view returns (address);
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
    function getDerivedPriceThreeOracles(address, address, address, uint8) external view returns (uint256);
}

interface IFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IMoonwellOracle {
    function getUnderlyingPrice(address mToken) external view returns (uint256);
}

interface IComptrollerView {
    function enterMarkets(address[] calldata cTokens) external returns (uint256[] memory);
    function oracle() external view returns (address);
}

interface IMToken {
    function mint(uint256 mintAmount) external returns (uint256);
    function borrow(uint256 borrowAmount) external returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function borrowBalanceStored(address) external view returns (uint256);
}

contract MoonwellPatchTest is Test {
    address constant CLPOOL_WSTETH_WRSETH = 0x14dcCDd311Ab827c42CCA448ba87B1ac1039e2A4;
    address constant CLPOOL_WSTETH_WETH = 0x861A2922bE165a5Bd41b1E482B49216b465e1B5F;
    address constant V3POOL_WRSETH_WETH = 0x16e25fAcBA67a40dA3436ab9E2E00C30daB0dD97;
    address constant WRSETH = 0xEDfa23602D0EC14714057867A78d01e94176BEA0;
    address constant MW_RSETH = 0xfC41B49d064Ac646015b459C522820DB9472F4B5;
    address constant MW_STETH = 0x627Fe393Bc6EdDA28e99AE648fD6fF362514304b;
    address constant WSTETH = 0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant COMPTROLLER = 0xfBb21d0380beE3312B33c4353c8936a0F13EF26C;

    /// the patched contract: the wrsETH composite oracle (ETH/USD x wrsETH/ETH)
    address constant WRSETH_COMPOSITE = 0x79C613B4f07080963C3B0CA58Eb2745dD4C744A5;
    /// the (unpatched) wstETH composite oracle (ETH/USD x stETH/ETH x wstETH/stETH)
    address constant WSTETH_COMPOSITE = 0xa5A5892bCfca4642c6bD789Ca75f27774309Dcb7;
    /// the wrsETH/ETH feed that reported 1,649,934.6
    address constant WRSETH_ETH_FEED = 0xd7221b10FBBC1e1ba95Fd0B4D031C15f7F365296;

    uint256 constant BLOCK = 37722882 - 1;
    string constant PATCHED_RUNTIME = "patch/runtime/0x79c613b4f07080963c3b0ca58eb2745dd4c744a5.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", BLOCK);
        vm.label(WRSETH_COMPOSITE, "wrsETH CompositeOracle");
        vm.label(WRSETH_ETH_FEED, "wrsETH/ETH feed");
        vm.label(MW_RSETH, "mwrsETH");
        vm.label(MW_STETH, "mwstETH");
    }

    function _applyPatch() internal {
        vm.etch(WRSETH_COMPOSITE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already has code at this test contract's first CREATE address
    /// (the original test's setUp hits CreateCollision there), so deploy with CREATE2.
    function _deployAttacker() internal returns (AttackContract) {
        return new AttackContract{salt: keccak256("moonwell-patch")}(
            CLPOOL_WSTETH_WRSETH,
            CLPOOL_WSTETH_WETH,
            V3POOL_WRSETH_WETH,
            WRSETH,
            MW_RSETH,
            MW_STETH,
            COMPTROLLER,
            WSTETH,
            WETH
        );
    }

    /// Control: the unpatched oracle prices dust wrsETH at ~$5.8B per token and the attack profits.
    function test_vulnerable_exploitBorrowsAgainstDust() public {
        uint256 marketBefore = IERC20(WSTETH).balanceOf(MW_STETH);
        AttackContract attacker = _deployAttacker();
        attacker.attack();

        uint256 profit = IERC20(WETH).balanceOf(address(attacker));
        emit log_named_uint("vulnerable: wrsETH price (1e18)", IMoonwellOracle(IComptrollerView(COMPTROLLER).oracle()).getUnderlyingPrice(MW_RSETH));
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: mwstETH wstETH lost", marketBefore - IERC20(WSTETH).balanceOf(MW_STETH), 18);
        emit log_named_decimal_uint("vulnerable: attacker wstETH debt", IMToken(MW_STETH).borrowBalanceStored(address(attacker)), 18);
        assertGt(profit, 24 ether, "vulnerable oracle should let the attacker profit");
    }

    /// The patched oracle rejects the multiplier: the borrow reverts and nothing leaves Moonwell.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 marketBefore = IERC20(WSTETH).balanceOf(MW_STETH);
        AttackContract attacker = _deployAttacker();

        vm.expectRevert(bytes("CLCOracle: Multiplier out of bounds"));
        attacker.attack();

        emit log_named_decimal_uint("patched: attacker WETH", IERC20(WETH).balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: mwstETH wstETH before", marketBefore, 18);
        emit log_named_decimal_uint("patched: mwstETH wstETH after", IERC20(WSTETH).balanceOf(MW_STETH), 18);
        assertEq(IERC20(WETH).balanceOf(address(attacker)), 0, "no WETH profit");
        assertEq(IERC20(WSTETH).balanceOf(MW_STETH), marketBefore, "mwstETH keeps its wstETH");
        assertEq(IMToken(MW_STETH).borrowBalanceStored(address(attacker)), 0, "no debt was opened");
        assertEq(IMToken(MW_RSETH).balanceOf(address(attacker)), 0, "the dust mint was unwound");
    }

    /// The patched 3-oracle path prices wstETH exactly like the live (unpatched) wstETH composite:
    /// real exchange rates (stETH/ETH ~0.9995, wstETH/stETH ~1.218) pass the bound unchanged.
    function test_patched_threeOraclePathUnchangedForWstETH() public {
        _applyPatch();
        ICompositeOracle wst = ICompositeOracle(WSTETH_COMPOSITE);
        (, int256 live,,,) = wst.latestRoundData();
        uint256 viaPatched = ICompositeOracle(WRSETH_COMPOSITE).getDerivedPriceThreeOracles(
            wst.base(), wst.multiplier(), wst.secondMultiplier(), 18
        );
        emit log_named_uint("wstETH price, live composite", uint256(live));
        emit log_named_uint("wstETH price, patched code ", viaPatched);
        assertEq(viaPatched, uint256(live), "patched code must price real rates exactly as before");
    }

    /// With a sane wrsETH/ETH rate the patched oracle prices wrsETH and an honest user can borrow.
    function test_patched_saneRatePricesAndBorrowWorks() public {
        _applyPatch();
        // Stand-in for a healthy wrsETH/ETH feed: 1.06 wrsETH/ETH, a consistent Chainlink round.
        int256 rate = 1.06e18;
        vm.mockCall(
            WRSETH_ETH_FEED,
            abi.encodeWithSelector(IFeed.latestRoundData.selector),
            abi.encode(uint80(1), rate, block.timestamp, block.timestamp, uint80(1))
        );

        (, int256 ethUsd,,,) = IFeed(ICompositeOracle(WRSETH_COMPOSITE).base()).latestRoundData(); // 8 decimals
        uint256 expected = uint256(ethUsd) * 1e10 * uint256(rate) / 1e18;
        uint256 price = IMoonwellOracle(IComptrollerView(COMPTROLLER).oracle()).getUnderlyingPrice(MW_RSETH);
        emit log_named_uint("patched: wrsETH price with a 1.06 rate (1e18)", price);
        assertEq(price, expected, "price = ETH/USD x rate, as before the patch");

        address alice = makeAddr("alice");
        deal(WRSETH, alice, 1 ether);
        vm.startPrank(alice);
        IERC20(WRSETH).approve(MW_RSETH, 1 ether);
        assertEq(IMToken(MW_RSETH).mint(1 ether), 0, "mint ok");
        address[] memory markets = new address[](1);
        markets[0] = MW_RSETH;
        IComptrollerView(COMPTROLLER).enterMarkets(markets);
        assertEq(IMToken(MW_STETH).borrow(0.1 ether), 0, "borrow ok");
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice borrowed wstETH", IERC20(WSTETH).balanceOf(alice), 18);
        assertEq(IERC20(WSTETH).balanceOf(alice), 0.1 ether, "alice received her wstETH");
        assertEq(IMToken(MW_STETH).borrowBalanceStored(alice), 0.1 ether, "debt recorded");
    }

    /// An implausibly low rate is rejected too (the band is two-sided).
    function test_patched_rejectsRateBelowBand() public {
        _applyPatch();
        vm.mockCall(
            WRSETH_ETH_FEED,
            abi.encodeWithSelector(IFeed.latestRoundData.selector),
            abi.encode(uint80(1), int256(0.4e18), block.timestamp, block.timestamp, uint80(1))
        );
        vm.expectRevert(bytes("CLCOracle: Multiplier out of bounds"));
        ICompositeOracle(WRSETH_COMPOSITE).latestRoundData();
    }
}
