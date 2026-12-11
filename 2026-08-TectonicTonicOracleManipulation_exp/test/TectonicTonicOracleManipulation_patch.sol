// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

// Patch test for the Tectonic TONIC over-borrow (Cronos, fork block 90,897,109).
//
// The patched contract is Tectonic's price oracle, TectonicOracleAdapter at 0xD360D8…754A
// (verified on Sourcify; source set in patch/verified/, patched file in patch/src/). The fix adds a
// per-market ceiling on the feed answer (`maxOracleAnswer`, owner-set like the feed registration
// itself) and makes getUnderlyingPrice() revert when the feed reports more than that ceiling.
// patch/build-runtime.py compiles it with the verified settings and writes the runtime etched here.
//
// Run: _shared/run_poc.sh 2026-08-TectonicTonicOracleManipulation_exp --match-path test/TectonicTonicOracleManipulation_patch.sol -vv

address constant POSITION = 0x2dc6A36F4e5eeEFE112C01569de96dEa496Bb618;
address constant TECTONIC_SOCKET = 0xb3831584acb95ED9cCb0C11f677B5AD01DeaeEc0;
address constant TTONIC = 0xfe6934FDf050854749945921fAA83191Bccf20Ad;
address constant TUSDC = 0xB3bbf1bE947b245Aef26e3B6a9D777d7703F4c8e;
address constant TUSDT = 0xA683fdfD9286eeDfeA81CF6dA14703DA683c44E5;
address constant USDC = 0xc21223249CA28397B4B6541dfFaEcC539BfF0c59;
address constant USDT = 0x66e428c3f67a68878562e79A0234c1F83c208770;
address constant ORACLE = 0xD360D8cABc1b2e56eCf348BFF00D2Bd9F658754A;
address constant TONIC_FEED = 0x14f753940720C1Fa4247Cd464C7EA28c806d123F;

uint256 constant FORK_BLOCK = 90_897_109;
uint256 constant BORROW_USDC = 55_000_000e6;
uint256 constant BORROW_USDT = 45_000_000e6;

// The ceiling governance sets for the thin TONIC market, in the feed's 12 decimals: $1e-7 per TONIC,
// about 10x the pre-pump answer of 10,622 reported in the write-up (the fork's answer is 2,076,321).
uint256 constant TONIC_MAX_ANSWER = 100_000;

string constant PATCHED_RUNTIME = "patch/runtime/0xd360d8cabc1b2e56ecf348bff00d2bd9f658754a.hex";

interface ITToken {
    function borrow(uint256 borrowAmount) external returns (uint256);
    function borrowBalanceStored(address account) external view returns (uint256);
    function getCash() external view returns (uint256);
}

interface IOracleAdapter {
    function getUnderlyingPrice(address tToken) external view returns (uint256);
    function owner() external view returns (address);
    // added by the patch
    function maxOracleAnswer(address tToken) external view returns (uint256);
    function setMaxOracleAnswer(address tToken, uint256 maxAnswer) external;
}

interface IFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface ISocket {
    function getAccountLiquidity(address account) external view returns (uint256 err, uint256 liquidity, uint256 shortfall);
}

contract TectonicTonicOracleManipulationPatchTest is Test {
    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8561", FORK_BLOCK);
    }

    function _applyPatch() internal {
        vm.etch(ORACLE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Governance configures the ceiling for the TONIC market (the same owner that registers feeds).
    function _setTonicCeiling() internal {
        vm.prank(IOracleAdapter(ORACLE).owner());
        IOracleAdapter(ORACLE).setMaxOracleAnswer(TTONIC, TONIC_MAX_ANSWER);
    }

    /// The PoC's attack: the position, holding tTONIC posted at the pumped mark, borrows the stables.
    function _attack() internal {
        vm.startPrank(POSITION);
        require(ITToken(TUSDC).borrow(BORROW_USDC) == 0, "USDC borrow failed");
        require(ITToken(TUSDT).borrow(BORROW_USDT) == 0, "USDT borrow failed");
        vm.stopPrank();
    }

    function test_vulnerable_overBorrowDrainsStables() public {
        uint256 cashUsdc = ITToken(TUSDC).getCash();
        uint256 cashUsdt = ITToken(TUSDT).getCash();
        emit log_named_decimal_uint("TONIC price from oracle (1e18)", IOracleAdapter(ORACLE).getUnderlyingPrice(TTONIC), 18);
        (, uint256 liq,) = ISocket(TECTONIC_SOCKET).getAccountLiquidity(POSITION);
        emit log_named_decimal_uint("Position liquidity (USD)", liq, 18);

        _attack();

        assertEq(IERC20(USDC).balanceOf(POSITION), BORROW_USDC, "USDC drained");
        assertEq(IERC20(USDT).balanceOf(POSITION), BORROW_USDT, "USDT drained");
        assertEq(ITToken(TUSDC).getCash(), cashUsdc - BORROW_USDC);
        assertEq(ITToken(TUSDT).getCash(), cashUsdt - BORROW_USDT);
        emit log_named_decimal_uint("USDC borrowed", IERC20(USDC).balanceOf(POSITION), 6);
        emit log_named_decimal_uint("USDT borrowed", IERC20(USDT).balanceOf(POSITION), 6);
        emit log_named_decimal_uint("tUSDC cash left", ITToken(TUSDC).getCash(), 6);
    }

    function test_patched_exploitBlocked() public {
        _applyPatch();
        _setTonicCeiling();
        uint256 cashUsdc = ITToken(TUSDC).getCash();
        uint256 cashUsdt = ITToken(TUSDT).getCash();
        uint256 debtUsdc = ITToken(TUSDC).borrowBalanceStored(POSITION);
        uint256 debtUsdt = ITToken(TUSDT).borrowBalanceStored(POSITION);
        (, int256 answer,,,) = IFeed(TONIC_FEED).latestRoundData();
        emit log_named_int("TONIC/USD feed answer (12 dec)", answer);
        emit log_named_uint("TONIC ceiling (12 dec)", IOracleAdapter(ORACLE).maxOracleAnswer(TTONIC));

        // Same calls as the PoC: the socket prices tTONIC through the oracle, which now refuses the pumped mark.
        vm.startPrank(POSITION);
        vm.expectRevert(bytes("Oracle answer above circuit breaker"));
        ITToken(TUSDC).borrow(BORROW_USDC);
        vm.expectRevert(bytes("Oracle answer above circuit breaker"));
        ITToken(TUSDT).borrow(BORROW_USDT);
        vm.stopPrank();

        assertEq(IERC20(USDC).balanceOf(POSITION), 0, "no USDC borrowed");
        assertEq(IERC20(USDT).balanceOf(POSITION), 0, "no USDT borrowed");
        assertEq(ITToken(TUSDC).borrowBalanceStored(POSITION), debtUsdc, "no new USDC debt");
        assertEq(ITToken(TUSDT).borrowBalanceStored(POSITION), debtUsdt, "no new USDT debt");
        assertEq(ITToken(TUSDC).getCash(), cashUsdc, "tUSDC cash intact");
        assertEq(ITToken(TUSDT).getCash(), cashUsdt, "tUSDT cash intact");
        emit log_named_decimal_uint("tUSDC cash kept", ITToken(TUSDC).getCash(), 6);
        emit log_named_decimal_uint("tUSDT cash kept", ITToken(TUSDT).getCash(), 6);
    }

    /// TONIC priced inside the ceiling still works as collateral. With the feed at the ceiling
    /// ($1e-7, ~10x the pre-pump mark) the patched oracle returns exactly what the original returns,
    /// the socket computes the same borrowing power for the tTONIC holder, and a borrow within that
    /// power goes through. (The anvil snapshot only holds the tTONIC slots the PoC touched, so a
    /// fresh supplier cannot mint tTONIC offline; the existing tTONIC position is used instead.)
    function test_patched_tonicInsideCeilingStillBorrows() public {
        (uint80 rid,, uint256 startedAt, uint256 updatedAt, uint80 ansIn) = IFeed(TONIC_FEED).latestRoundData();
        vm.mockCall(
            TONIC_FEED,
            abi.encodeWithSelector(IFeed.latestRoundData.selector),
            abi.encode(rid, int256(TONIC_MAX_ANSWER), startedAt, updatedAt, ansIn)
        );
        uint256 priceBefore = IOracleAdapter(ORACLE).getUnderlyingPrice(TTONIC);
        (, uint256 liqBefore,) = ISocket(TECTONIC_SOCKET).getAccountLiquidity(POSITION);

        _applyPatch();
        _setTonicCeiling();
        uint256 price = IOracleAdapter(ORACLE).getUnderlyingPrice(TTONIC);
        (uint256 err, uint256 liq, uint256 shortfall) = ISocket(TECTONIC_SOCKET).getAccountLiquidity(POSITION);
        assertEq(price, priceBefore, "same price as the original oracle");
        assertEq(price, TONIC_MAX_ANSWER * 1e6, "answer scaled to 36 - 12 - 18 = 6 decimals");
        assertEq(liq, liqBefore, "same borrowing power as with the original oracle");
        assertEq(err, 0);
        assertEq(shortfall, 0);
        assertGt(liq, 0);
        emit log_named_decimal_uint("Borrowing power with TONIC at the ceiling (USD)", liq, 18);

        uint256 debtBefore = ITToken(TUSDC).borrowBalanceStored(POSITION);
        uint256 amount = (liq / 2) / 1e12; // half the borrowing power, in 6-decimal USDC
        vm.prank(POSITION);
        assertEq(ITToken(TUSDC).borrow(amount), 0, "borrow within the real collateral value succeeds");
        assertEq(IERC20(USDC).balanceOf(POSITION), amount);
        assertGe(ITToken(TUSDC).borrowBalanceStored(POSITION), debtBefore + amount, "debt grows by the borrow (plus accrued interest)");
        emit log_named_decimal_uint("USDC borrowed", amount, 6);
    }

    /// Markets without a ceiling (the default after the upgrade) are priced exactly as before,
    /// and the stablecoin path is untouched; only the owner can set a ceiling.
    function test_patched_otherMarketsUnchanged() public {
        uint256 tonicBefore = IOracleAdapter(ORACLE).getUnderlyingPrice(TTONIC);
        uint256 usdcBefore = IOracleAdapter(ORACLE).getUnderlyingPrice(TUSDC);
        uint256 usdtBefore = IOracleAdapter(ORACLE).getUnderlyingPrice(TUSDT);

        _applyPatch();
        assertEq(IOracleAdapter(ORACLE).maxOracleAnswer(TTONIC), 0, "no ceiling until governance sets one");
        assertEq(IOracleAdapter(ORACLE).getUnderlyingPrice(TTONIC), tonicBefore);
        assertEq(IOracleAdapter(ORACLE).getUnderlyingPrice(TUSDC), usdcBefore);
        assertEq(IOracleAdapter(ORACLE).getUnderlyingPrice(TUSDT), usdtBefore);

        vm.prank(POSITION);
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        IOracleAdapter(ORACLE).setMaxOracleAnswer(TTONIC, type(uint256).max);
    }
}
