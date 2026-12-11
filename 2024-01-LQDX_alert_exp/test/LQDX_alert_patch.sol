// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the LQDX / LiquidXv2Zap approval drain (Jan 2024).
//
// The fix (patch/fix.diff): deposit() and withdraw() start with
// `require(account == msg.sender || operators[msg.sender], "LiquidXv2Zap: FORBIDDEN")`,
// the two lines LiquidX added in its redeployed Zap (0xdc7667…26e1). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/LiquidXv2Zap.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-01-LQDX_alert_exp --match-path test/LQDX_alert_patch.sol -vv

interface IZapPatchTest {
    struct swapRouter {
        string platform;
        address tokenIn;
        address tokenOut;
        uint256 amountOutMin;
        uint256 meta;
        uint256 percent;
    }

    struct swapLine {
        swapRouter[] swaps;
    }

    struct swapBlock {
        swapLine[] lines;
    }

    struct swapPath {
        swapBlock[] path;
    }

    function deposit(
        address account,
        address token,
        address tokenM,
        swapPath calldata path,
        address token0,
        address token1,
        uint256[3] calldata amount,
        uint256 basketId
    ) external payable returns (uint256);

    function withdraw(
        address account,
        address token0,
        address token1,
        uint256 amount,
        address tokenOut,
        uint256 basketId,
        address tokenM,
        swapPath calldata wpath,
        uint256[3] memory amountMin
    ) external returns (uint256);
}

interface IERC20PatchTest {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
}

interface IPairPatchTest {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

contract LQDXZapPatchTest is Test {
    IERC20PatchTest internal constant WETH = IERC20PatchTest(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20PatchTest internal constant LQDX = IERC20PatchTest(0x872952d3c1Caf944852c5ADDa65633F1Ef218A26);
    IZapPatchTest internal constant ZAP = IZapPatchTest(0x364f17A23AE4350319b7491224d10dF5796190bC);
    address internal constant PAIR = 0x1884C3D0ac1A3ACF0698b2a19866cee4cE27c31A;
    string constant PATCHED_RUNTIME = "patch/runtime/0x364f17a23ae4350319b7491224d10df5796190bc.hex";

    address internal victim = address(0x1);
    address internal attacker = address(0xbad);

    // Same pre-state as test/LQDX_alert_exp.sol: the victim holds 10 WETH and approves the Zap for it.
    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 19_165_893);
        vm.label(address(ZAP), "LiquidXv2Zap");
        vm.label(PAIR, "WETH/LQDX pair");
        vm.deal(victim, 1 ether);
        vm.deal(attacker, 1 ether);
        deal(address(WETH), victim, 10 ether);
        vm.prank(victim);
        WETH.approve(address(ZAP), 10 ether);
    }

    function _applyPatch() internal {
        vm.etch(address(ZAP), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _emptyPath() internal pure returns (IZapPatchTest.swapPath memory p) {}

    /// The exploit call from test/LQDX_alert_exp.sol, sent by `caller` with `account` = victim.
    function _depositFor(address caller, address account) internal returns (uint256 lp) {
        uint256[3] memory amounts = [WETH.allowance(account, address(ZAP)), uint256(0), uint256(0)];
        vm.prank(caller);
        lp = ZAP.deposit(account, address(WETH), address(WETH), _emptyPath(), address(WETH), address(LQDX), amounts, 0);
    }

    /// Control: on the original Zap anyone spends the victim's whole 10 WETH approval.
    function test_vulnerable_approvalSpentWithoutConsent() public {
        (uint112 lqdxBefore, uint112 wethBefore,) = IPairPatchTest(PAIR).getReserves();
        _depositFor(attacker, victim);
        (uint112 lqdxAfter, uint112 wethAfter,) = IPairPatchTest(PAIR).getReserves();

        emit log_named_decimal_uint("vulnerable: victim WETH after", WETH.balanceOf(victim), 18);
        emit log_named_decimal_uint("vulnerable: victim allowance after", WETH.allowance(victim, address(ZAP)), 18);
        emit log_named_decimal_uint("vulnerable: pool WETH before", wethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH after", wethAfter, 18);
        assertEq(WETH.balanceOf(victim), 0, "victim's 10 WETH spent by the attacker");
        assertEq(WETH.allowance(victim, address(ZAP)), 0, "allowance consumed");
        assertEq(uint256(wethAfter), uint256(wethBefore) + 10 ether, "victim's WETH pushed into the pool");
        assertLt(lqdxAfter, lqdxBefore);
    }

    /// Patched: the same call by the attacker reverts; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint112 lqdxBefore, uint112 wethBefore,) = IPairPatchTest(PAIR).getReserves();

        uint256[3] memory amounts = [WETH.allowance(victim, address(ZAP)), uint256(0), uint256(0)];
        vm.prank(attacker);
        vm.expectRevert(bytes("LiquidXv2Zap: FORBIDDEN"));
        ZAP.deposit(victim, address(WETH), address(WETH), _emptyPath(), address(WETH), address(LQDX), amounts, 0);

        (uint112 lqdxAfter, uint112 wethAfter,) = IPairPatchTest(PAIR).getReserves();
        emit log_named_decimal_uint("patched: victim WETH after", WETH.balanceOf(victim), 18);
        emit log_named_decimal_uint("patched: victim allowance after", WETH.allowance(victim, address(ZAP)), 18);
        emit log_named_decimal_uint("patched: pool WETH after", wethAfter, 18);
        assertEq(WETH.balanceOf(victim), 10 ether, "victim keeps 10 WETH");
        assertEq(WETH.allowance(victim, address(ZAP)), 10 ether, "allowance untouched");
        assertEq(wethAfter, wethBefore, "pool WETH unchanged");
        assertEq(lqdxAfter, lqdxBefore, "pool LQDX unchanged");
        assertEq(IERC20PatchTest(PAIR).balanceOf(victim), 0, "no LP forced on the victim");
    }

    /// Patched: the victim zaps its own WETH into LP and withdraws it again; an attacker cannot
    /// pull the victim's approved LP through withdraw(victim, ...) either.
    function test_patched_selfDepositAndWithdrawStillWork() public {
        _applyPatch();

        uint256 lp = _depositFor(victim, victim);
        emit log_named_decimal_uint("patched: LP minted to victim", lp, 18);
        assertGt(lp, 0, "self-deposit mints LP");
        assertEq(IERC20PatchTest(PAIR).balanceOf(victim), lp, "LP delivered to the depositor");
        assertEq(WETH.balanceOf(victim), 0, "victim spent its own 10 WETH");

        vm.prank(victim);
        IERC20PatchTest(PAIR).approve(address(ZAP), lp);
        uint256[3] memory minOut;

        vm.prank(attacker);
        vm.expectRevert(bytes("LiquidXv2Zap: FORBIDDEN"));
        ZAP.withdraw(victim, address(WETH), address(LQDX), lp, address(WETH), 0, address(WETH), _emptyPath(), minOut);
        assertEq(IERC20PatchTest(PAIR).balanceOf(victim), lp, "attacker cannot pull the victim's LP");

        vm.prank(victim);
        uint256 out =
            ZAP.withdraw(victim, address(WETH), address(LQDX), lp, address(WETH), 0, address(WETH), _emptyPath(), minOut);
        emit log_named_decimal_uint("patched: WETH back from own withdraw", out, 18);
        assertEq(IERC20PatchTest(PAIR).balanceOf(victim), 0, "LP redeemed");
        assertEq(WETH.balanceOf(victim), out, "WETH returned to the owner");
        assertGt(out, 0, "own withdraw pays out WETH");
        // The rest of the 10 WETH sits in the LQDX the deposit refunded (thin pool, ~half swapped).
        emit log_named_decimal_uint("patched: LQDX refunded to victim", LQDX.balanceOf(victim), 18);
        assertGt(LQDX.balanceOf(victim), 0, "deposit refunded leftover LQDX to the depositor");
    }
}
