// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {BurntbubbaExploit as PlaygroundExploit} from "./2023-11-Burntbubba.sol";

// Patch verification for the Burntbubba / FarmingLPToken (Nov 2023) share-minting exploit.
//
// The fix (patch/fix.diff): deposit() and depositWithSushi() mint
// `amountLP * totalShares() / withdrawableTotalLPs` shares, the same LP-per-share rate that
// withdraw()/emergencyWithdraw() pay out, instead of the caller-routed spot-price SUSHI quote
// (the quote only prices the first deposit into an empty instance). The patched runtime in
// patch/runtime/<address>.hex is patch/src/contracts/FarmingLPToken.sol compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the FarmingLPToken implementation that the fLP proxy delegates to.
//
// The attack is the Playground's exploit contract (test/2023-11-Burntbubba.sol), which
// mirrors test/Burntbubba_exp.sol without cheatcodes.
//
// Run offline: _shared/run_poc.sh 2023-11-Burntbubba_exp -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IRouterP {
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);
}

interface IFarmingLPTokenP {
    function deposit(
        uint256 amountLP,
        address[] calldata path0,
        address[] calldata path1,
        uint256 amountMin,
        address beneficiary,
        uint256 deadline
    ) external;
    function depositWithSushi(
        uint256 amount,
        address[] calldata path0,
        address[] calldata path1,
        uint256 amountLPMin,
        address beneficiary,
        uint256 deadline
    ) external;
    function emergencyWithdraw(address beneficiary) external;
    function approveMax() external;
    function withdrawableTotalLPs() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function sharesOf(address) external view returns (uint256);
    function withdrawableLPsOf(address) external view returns (uint256);
}

contract BurntbubbaPatchTest is Test {
    address constant AST = 0x27054b13b1B798B345b591a4d22e6562d47eA75a;
    address constant SUSHI = 0x6B3595068778DD592e39A122f4f5a5cF09C90fE2;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant SUSHI_USDC_LP = 0x397FF1542f962076d0BFE58eA045FfA2d347ACa0; // USDC/WETH SLP
    IRouterP constant ROUTER = IRouterP(0xd9e1cE17f2641f24aE83637ab66a2cca9C378B9F);
    IFarmingLPTokenP constant FLP = IFarmingLPTokenP(0xa44e79a2c9a8965e7A6FA77BF0ca8FAF50e6C73E); // proxy
    address constant FLP_IMPL = 0x44D1C6b94B282c678c95B7f4B18de5A53EA4Fa9f; // vulnerable implementation
    string constant PATCHED_RUNTIME = "patch/runtime/0x44d1c6b94b282c678c95b7f4b18de5a53ea4fa9f.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_680_254);
        // anvil_state.json stores the two pairs the attack creates (USDC/AST, SUSHI/AST) as
        // one-byte "0x00" code placeholders; on chain they were empty at this block. Clear them so
        // createPair does not hit CreateCollision (the original PoC fails offline on exactly this).
        vm.etch(0xd3A115077FCfD8f9F1734bCD4cAE19994226C131, "");
        vm.etch(0xd47f61BFCeA6e64F9D3FEC529C44153E04CB73B9, "");
        vm.label(address(FLP), "FarmingLPToken");
        vm.label(FLP_IMPL, "FarmingLPToken impl");
    }

    function _applyPatch() internal {
        vm.etch(FLP_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (PlaygroundExploit exploit) {
        exploit = new PlaygroundExploit();
        deal(AST, address(exploit), 2_062_557); // same seed as the PoC
    }

    // ------------------------------------------------------------------ the PoC attack

    /// Control: on the original code the attack walks off with ~1,597.51 USDC + 0.6549 WETH of other depositors' LP.
    function test_vulnerable_exploitDrainsPooledLP() public {
        PlaygroundExploit exploit = _deployExploit();
        uint256 lpBefore = FLP.withdrawableTotalLPs();
        exploit.testExploit();
        uint256 usdc = IERC20P(USDC).balanceOf(address(exploit));
        uint256 weth = IERC20P(WETH).balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: attacker USDC", usdc, 6);
        emit log_named_decimal_uint("vulnerable: attacker WETH", weth, 18);
        emit log_named_uint("vulnerable: fLP withdrawableTotalLPs before", lpBefore);
        emit log_named_uint("vulnerable: fLP withdrawableTotalLPs after", FLP.withdrawableTotalLPs());
        assertEq(usdc, 1_597_512_305, "attacker USDC profit");
        assertGt(weth, 0.65 ether, "attacker WETH profit");
        assertLt(FLP.withdrawableTotalLPs(), lpBefore / 10, "most of the pooled LP is gone");
    }

    /// The same attack against the patched code: the deposit mints a fair ~2.81 fLP instead of
    /// 132,925.9, the exploit's split arithmetic underflows, and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        PlaygroundExploit exploit = _deployExploit();
        uint256 lpBefore = FLP.withdrawableTotalLPs();
        uint256 sharesBefore = FLP.totalShares();
        uint256 slpHeld = IERC20P(SUSHI_USDC_LP).balanceOf(0xc2EdaD668740f1aA35E4D8f227fB8E17dcA888Cd); // MasterChef

        vm.expectRevert(stdError.arithmeticError);
        exploit.testExploit();

        emit log_named_uint("patched: fLP withdrawableTotalLPs after", FLP.withdrawableTotalLPs());
        assertEq(FLP.withdrawableTotalLPs(), lpBefore, "pooled LP untouched");
        assertEq(FLP.totalShares(), sharesBefore, "no shares minted");
        assertEq(IERC20P(SUSHI_USDC_LP).balanceOf(0xc2EdaD668740f1aA35E4D8f227fB8E17dcA888Cd), slpHeld, "MasterChef keeps the LP");
        assertEq(IERC20P(USDC).balanceOf(address(exploit)), 0, "no USDC gained");
        assertEq(IERC20P(WETH).balanceOf(address(exploit)), 0, "no WETH gained");
    }

    // ------------------------------------------------- the root cause, without the PoC's split

    /// Rig the two routing pools exactly like the PoC, deposit the attacker's real LP through
    /// them, then emergencyWithdraw every share. Returns (LP deposited, LP redeemed).
    function _riggedDepositAndExit() internal returns (uint256 lpIn, uint256 lpOut) {
        deal(USDC, address(this), 4e6);
        deal(WETH, address(this), 1e15);
        deal(AST, address(this), 20_000);
        deal(SUSHI, address(this), 400_000e18);
        IERC20P(USDC).approve(address(ROUTER), type(uint256).max);
        IERC20P(WETH).approve(address(ROUTER), type(uint256).max);
        IERC20P(AST).approve(address(ROUTER), type(uint256).max);
        IERC20P(SUSHI).approve(address(ROUTER), type(uint256).max);
        IERC20P(SUSHI_USDC_LP).approve(address(FLP), type(uint256).max);

        ROUTER.addLiquidity(USDC, WETH, 2e6, 1e15, 0, 0, address(this), block.timestamp);
        ROUTER.addLiquidity(USDC, AST, 2e6, 10e3, 0, 0, address(this), block.timestamp);
        ROUTER.addLiquidity(SUSHI, AST, 400_000e18, 10e3, 0, 0, address(this), block.timestamp);

        address[] memory path0 = new address[](3);
        (path0[0], path0[1], path0[2]) = (USDC, AST, SUSHI);
        address[] memory path1 = new address[](2);
        (path1[0], path1[1]) = (WETH, SUSHI);

        lpIn = IERC20P(SUSHI_USDC_LP).balanceOf(address(this));
        FLP.deposit(lpIn, path0, path1, 0, address(this), block.timestamp);
        emit log_named_decimal_uint("fLP shares minted", FLP.sharesOf(address(this)), 18);
        FLP.emergencyWithdraw(address(this));
        lpOut = IERC20P(SUSHI_USDC_LP).balanceOf(address(this));
        emit log_named_uint("SLP deposited", lpIn);
        emit log_named_uint("SLP redeemed", lpOut);
    }

    /// Control: on the original code a rigged deposit redeems ~834x the LP it brought.
    function test_vulnerable_riggedDepositRedeemsOthersLP() public {
        (uint256 lpIn, uint256 lpOut) = _riggedDepositAndExit();
        assertGt(lpOut, lpIn * 100, "rigged quote over-mints shares");
    }

    /// Patched: the same rigged deposit redeems at most the LP it brought.
    function test_patched_riggedDepositRedeemsOnlyOwnLP() public {
        _applyPatch();
        uint256 othersBefore = FLP.withdrawableTotalLPs();
        (uint256 lpIn, uint256 lpOut) = _riggedDepositAndExit();
        assertLe(lpOut, lpIn, "no LP beyond the deposit");
        assertGe(lpOut + 1, lpIn, "the depositor gets its own LP back");
        assertGe(FLP.withdrawableTotalLPs(), othersBefore, "other depositors keep their LP");
    }

    // ------------------------------------------------------------------ honest users

    /// An honest LP deposit through the canonical routes mints its pro-rata share and dilutes no one.
    function test_patched_honestDepositAndExit() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(USDC, alice, 2_000e6);
        deal(WETH, alice, 1 ether);
        vm.startPrank(alice);
        IERC20P(USDC).approve(address(ROUTER), type(uint256).max);
        IERC20P(WETH).approve(address(ROUTER), type(uint256).max);
        (,, uint256 lp) = ROUTER.addLiquidity(USDC, WETH, 2_000e6, 1 ether, 0, 0, alice, block.timestamp);
        IERC20P(SUSHI_USDC_LP).approve(address(FLP), lp);

        uint256 sharesBefore = FLP.totalShares();
        uint256 lpBefore = FLP.withdrawableTotalLPs();
        address[] memory path0 = new address[](3);
        (path0[0], path0[1], path0[2]) = (USDC, WETH, SUSHI);
        address[] memory path1 = new address[](2);
        (path1[0], path1[1]) = (WETH, SUSHI);
        FLP.deposit(lp, path0, path1, 0, alice, block.timestamp);
        vm.stopPrank();

        uint256 shares = FLP.sharesOf(alice);
        emit log_named_uint("alice SLP deposited", lp);
        emit log_named_decimal_uint("alice fLP shares", shares, 18);
        assertEq(shares, (lp * sharesBefore) / lpBefore, "shares at the pool's LP-per-share rate");
        assertApproxEqAbs(FLP.withdrawableLPsOf(alice), lp, 1, "claim equals the LP deposited");
        // existing holders' claim (their shares at the new rate) is not diluted
        assertGe((sharesBefore * FLP.withdrawableTotalLPs()) / FLP.totalShares() + 1, lpBefore, "no dilution");

        vm.prank(alice);
        FLP.emergencyWithdraw(alice);
        uint256 back = IERC20P(SUSHI_USDC_LP).balanceOf(alice);
        emit log_named_uint("alice SLP back", back);
        assertApproxEqAbs(back, lp, 1, "alice gets her LP back");
    }

    /// depositWithSushi (the other minting path) also mints pro-rata to the LP it adds.
    function test_patched_depositWithSushiMintsProRata() public {
        _applyPatch();
        address bob = makeAddr("bob");
        deal(SUSHI, bob, 1_000e18);
        uint256 sharesBefore = FLP.totalShares();
        uint256 lpBefore = FLP.withdrawableTotalLPs();
        address[] memory path0 = new address[](3);
        (path0[0], path0[1], path0[2]) = (SUSHI, WETH, USDC);
        address[] memory path1 = new address[](2);
        (path1[0], path1[1]) = (SUSHI, WETH);
        // the sparse fork dump lacks fLP's router allowances; approveMax() is public and re-sets them
        FLP.approveMax();
        vm.startPrank(bob);
        IERC20P(SUSHI).approve(address(FLP), 1_000e18);
        FLP.depositWithSushi(1_000e18, path0, path1, 0, bob, block.timestamp);
        vm.stopPrank();

        uint256 lpAdded = FLP.withdrawableTotalLPs() - lpBefore;
        uint256 shares = FLP.sharesOf(bob);
        emit log_named_uint("bob SLP added", lpAdded);
        emit log_named_decimal_uint("bob fLP shares", shares, 18);
        assertGt(lpAdded, 0, "liquidity added");
        assertEq(shares, (lpAdded * sharesBefore) / lpBefore, "shares at the pool's LP-per-share rate");
        assertApproxEqAbs(FLP.withdrawableLPsOf(bob), lpAdded, 1, "claim equals the LP added");
    }
}
