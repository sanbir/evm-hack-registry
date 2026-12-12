// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./../interface.sol";
import {ContractTest, IyToken} from "./YearnFinance_exp.sol";

// Patch verification for the Yearn / iEarn yUSDT exploit (April 2023).
//
// Root cause: the yUSDT vault (a USDT vault) has `fulcrum` set to bZx iUSDC, a USDC
// market. The vault values that position as if it were USDT (donated iUSDC inflates
// getPricePerFullShare), and rebalance() burns it into USDC that the vault never counts,
// collapsing the pool value to ~1 wei so the next deposit mints ~1.2 quadrillion yUSDT.
//
// The fix (patch/fix.diff): balanceFulcrum() returns 0 unless
// Fulcrum(fulcrum).loanTokenAddress() == token, and _balanceFulcrum() (used by
// _withdrawAll() in rebalance()) goes through the same check.
// patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-04-YearnFinance_exp --disable-block-gas-limit -vv
// (the ~33M-gas attack exceeds the fork block's 30M gas limit that forge 1.x applies by default)

interface IYUSDTView {
    function totalSupply() external view returns (uint256);
    function calcPoolValueInToken() external view returns (uint256);
    function getPricePerFullShare() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function deposit(uint256) external;
    function withdraw(uint256) external;
}

interface IiUSDC {
    function mint(address receiver, uint256 depositAmount) external returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function loanTokenAddress() external view returns (address);
}

contract YearnFinancePatchTest is Test {
    address constant YUSDT_ADDR = 0x83f798e925BcD4017Eb265844FDDAbb448f1707D;
    IYUSDTView constant YUSDT = IYUSDTView(YUSDT_ADDR);
    IiUSDC constant IUSDC = IiUSDC(0xF013406A0B1d544238083DF0B93ad0d2cBE0f65f);
    IUSDT constant USDT_ = IUSDT(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    IERC20 constant USDC_ = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 constant DAI_ = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    address constant CURVE_Y = 0x45F783CCE6B7FF23B2ab2D70e416cdb7D6055f51;

    string constant PATCHED_RUNTIME = "patch/runtime/0x83f798e925bcd4017eb265844fddabb448f1707d.hex";

    // The DeFiHackLabs attacker (test/YearnFinance_exp.sol) deployed as its own contract, so the
    // same attack runs against both versions. Deployed in setUp: its ~400-address debtor list
    // plus the ~33M-gas attack do not fit in one test call's gas.
    ContractTest attacker;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_036_774);
        vm.label(YUSDT_ADDR, "yUSDT");
        vm.label(address(IUSDC), "bZx iUSDC");
        attacker = new ContractTest();
    }

    function _applyPatch() internal {
        vm.etch(YUSDT_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched vault is exploited (same attack as test/YearnFinance_exp.sol).
    function test_vulnerable_yUSDTInflatedAndCurveDrained() public {
        uint256 supplyBefore = YUSDT.totalSupply();
        attacker.testExploit();
        emit log_named_decimal_uint("vulnerable: yUSDT totalSupply before", supplyBefore, 6);
        emit log_named_decimal_uint("vulnerable: yUSDT totalSupply after ", YUSDT.totalSupply(), 6);
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC_.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint("vulnerable: attacker DAI ", DAI_.balanceOf(address(attacker)), 18);
        assertGt(YUSDT.totalSupply(), supplyBefore * 1_000_000, "yUSDT supply blown up from a ~0 pool");
        assertGt(USDC_.balanceOf(address(attacker)), 1_900_000e6, "attacker profits in USDC");
    }

    /// Same attack against the patched vault: it reverts, nothing leaves the vault or Curve.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = YUSDT.totalSupply();
        uint256 poolBefore = YUSDT.calcPoolValueInToken();
        uint256 ppsBefore = YUSDT.getPricePerFullShare();
        uint256 curveYusdtBefore = YUSDT.balanceOf(CURVE_Y);

        vm.expectRevert(bytes("insufficient balance"));
        attacker.testExploit();

        emit log_named_decimal_uint("patched: yUSDT pool value (USDT)", YUSDT.calcPoolValueInToken(), 6);
        emit log_named_decimal_uint("patched: yUSDT price per share", YUSDT.getPricePerFullShare(), 18);
        assertEq(YUSDT.totalSupply(), supplyBefore, "no yUSDT minted");
        assertEq(YUSDT.calcPoolValueInToken(), poolBefore, "vault keeps its USDT value");
        assertEq(YUSDT.getPricePerFullShare(), ppsBefore, "share price unchanged");
        assertEq(YUSDT.balanceOf(CURVE_Y), curveYusdtBefore, "Curve Y pool keeps its yUSDT");
        assertEq(USDC_.balanceOf(address(attacker)), 0, "attacker gains no USDC");
    }

    /// The fix's mechanism in isolation: donated iUSDC no longer counts as USDT in the share price.
    function test_patched_donatedIUSDCDoesNotMovePrice() public {
        assertEq(IUSDC.loanTokenAddress(), address(USDC_), "the configured Fulcrum venue lends USDC");
        uint256 ppsVulnerable = YUSDT.getPricePerFullShare();
        _applyPatch();
        uint256 ppsBefore = YUSDT.getPricePerFullShare();
        assertEq(ppsBefore, ppsVulnerable, "patch does not change the price of an honest vault");

        address donor = makeAddr("donor");
        deal(address(USDC_), donor, 1_000_000e6);
        vm.startPrank(donor);
        USDC_.approve(address(IUSDC), type(uint256).max);
        uint256 minted = IUSDC.mint(donor, 1_000_000e6);
        IUSDC.transfer(YUSDT_ADDR, minted);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: iUSDC donated", minted, 6);
        emit log_named_decimal_uint("patched: price per share after donation", YUSDT.getPricePerFullShare(), 18);
        assertEq(YUSDT.getPricePerFullShare(), ppsBefore, "donated iUSDC is not counted");
    }

    /// An honest depositor still gets its USDT back from the patched vault.
    function test_patched_depositWithdrawRoundTrip() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 100_000e6;
        deal(address(USDT_), alice, amount);

        uint256 ppsBefore = YUSDT.getPricePerFullShare();
        vm.startPrank(alice);
        USDT_.approve(YUSDT_ADDR, amount);
        YUSDT.deposit(amount);
        uint256 shares = YUSDT.balanceOf(alice);
        YUSDT.withdraw(shares);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice shares", shares, 6);
        emit log_named_decimal_uint("patched: alice USDT back", USDT_.balanceOf(alice), 6);
        assertGt(shares, 0, "shares minted");
        assertApproxEqRel(YUSDT.getPricePerFullShare(), ppsBefore, 1e8, "price per share unchanged (1e-10)");
        assertApproxEqAbs(USDT_.balanceOf(alice), amount, 2, "alice gets her USDT back");
    }
}
