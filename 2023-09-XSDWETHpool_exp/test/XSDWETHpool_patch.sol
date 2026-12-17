// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {XSDWETHpoolDrain} from "./2023-09-XSDWETHpool.sol";

// Patch verification for the BankX / XSD Router (Sept 2023, BSC).
//
// The fix (patch/fix.diff): Router.swapXSDForETH() sends the swap's ETH output LAST,
// after the XSD.burnpoolXSD(amountInMax/10) pool burn and refreshPID(), instead of
// before them. The caller can no longer run code between depositing its XSD and the
// router's burn, so it cannot pull its deposit back out and have the burn land on the
// pool's own reserve. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/2023-09-XSDWETHpool.sol), a
// verbatim copy of the inline attack in test/XSDWETHpool_exp.sol.
//
// Run: _shared/run_poc.sh 2023-09-XSDWETHpool_exp --match-path test/XSDWETHpool_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IRouterLike {
    function swapXSDForETH(uint256 amountOut, uint256 amountInMax) external;
}

interface IPoolLike {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

interface IPIDLike {
    function bucket1() external view returns (bool);
}

contract XSDWETHpoolPatchTest is Test {
    address constant ROUTER = 0xfADDa925e10d07430f5d7461689fd90d3D81bB48;
    IERC20Like constant XSD = IERC20Like(0x39400E67820c88A9D67F4F9c1fbf86f3D688e9F6);
    IERC20Like constant WBNB = IERC20Like(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IPoolLike constant POOL = IPoolLike(0xbfBcB8BDE20cc6886877DD551b337833F3e0d96d);
    address constant PID = 0x82a6405B9C38Eb1d012c7B06642dcb3D7792981B;

    uint256 constant XSD_BAG = 39_566_238_265_722_260_955_438; // the PoC's deal() amount
    string constant PATCHED_RUNTIME = "patch/runtime/0xfadda925e10d07430f5d7461689fd90d3d81bb48.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 32_086_901 - 1);
        vm.label(ROUTER, "Router");
        vm.label(address(XSD), "XSD");
        vm.label(address(WBNB), "WBNB");
        vm.label(address(POOL), "XSDWETHpool");
        vm.label(PID, "PIDController");
    }

    function _applyPatch() internal {
        vm.etch(ROUTER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _newAttacker() internal returns (XSDWETHpoolDrain attacker) {
        attacker = new XSDWETHpoolDrain();
        deal(address(XSD), address(attacker), XSD_BAG);
    }

    /// Makes PIDController.bucket1() return false, so the router's burn branch runs.
    function _forceBurnBranch() internal {
        vm.mockCall(PID, abi.encodeWithSelector(IPIDLike.bucket1.selector), abi.encode(false));
    }

    function _logReserves(string memory tag) internal {
        (uint112 r0, uint112 r1,) = POOL.getReserves();
        emit log_named_decimal_uint(string.concat(tag, ": pool XSD reserve"), r0, 18);
        emit log_named_decimal_uint(string.concat(tag, ": pool WBNB reserve"), r1, 18);
    }

    /// Control: on the original Router the attack drains the pool's WBNB.
    function test_vulnerable_exploitDrainsPool() public {
        XSDWETHpoolDrain attacker = _newAttacker();
        (, uint112 wbnbBefore,) = POOL.getReserves();
        attacker.run();
        (, uint112 wbnbAfter,) = POOL.getReserves();
        uint256 profit = WBNB.balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        _logReserves("vulnerable: after");
        assertEq(profit, 56_964_339_410_199_718_035, "vulnerable Router should be drained");
        assertLt(wbnbAfter, wbnbBefore / 100, "pool WBNB side drained");
    }

    /// The patched Router: the same attack reverts, the pool keeps its reserves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        XSDWETHpoolDrain attacker = _newAttacker();
        (uint112 xsdBefore, uint112 wbnbBefore,) = POOL.getReserves();
        emit log_named_uint("patched: bucket1 at the fork block (1 = burn skipped)", IPIDLike(PID).bucket1() ? 1 : 0);
        vm.expectRevert(bytes("XSDWETH: K"));
        attacker.run();
        (uint112 xsdAfter, uint112 wbnbAfter,) = POOL.getReserves();
        _logReserves("patched: after");
        assertEq(WBNB.balanceOf(address(attacker)), 0, "attacker gains no WBNB");
        assertEq(XSD.balanceOf(address(attacker)), XSD_BAG, "attacker keeps only its own XSD");
        assertEq(xsdAfter, xsdBefore, "pool XSD reserve unchanged");
        assertEq(wbnbAfter, wbnbBefore, "pool WBNB reserve unchanged");
    }

    /// Same attack on the patched Router with the burn branch forced on (bucket1 mocked to
    /// false): the burn now fires while the attacker's deposit is still in the pool, and the
    /// attacker's buy-out swap in its ETH fallback fails the pool's K check.
    function test_patched_exploitBlockedWhenBurnFires() public {
        _applyPatch();
        _forceBurnBranch();
        XSDWETHpoolDrain attacker = _newAttacker();
        (uint112 xsdBefore, uint112 wbnbBefore,) = POOL.getReserves();
        vm.expectRevert(bytes("TransferHelper::safeTransferETH: ETH transfer failed"));
        attacker.run();
        (uint112 xsdAfter, uint112 wbnbAfter,) = POOL.getReserves();
        assertEq(WBNB.balanceOf(address(attacker)), 0, "attacker gains no WBNB");
        assertEq(xsdAfter, xsdBefore, "pool XSD reserve unchanged");
        assertEq(wbnbAfter, wbnbBefore, "pool WBNB reserve unchanged");
    }

    /// The patched Router still serves an honest XSD -> BNB swap, burn included: the user gets
    /// its BNB, and the burn takes amountInMax/10 out of the XSD the user just paid in, never out
    /// of the reserve the pool held before the swap.
    function test_patched_honestSwapStillWorks() public {
        _applyPatch();
        _forceBurnBranch();
        address user = makeAddr("user");
        uint256 amountOut = 1 ether; // 1 BNB
        uint256 amountInMax = 3_800 ether; // spot quote is ~3,412 XSD
        deal(address(XSD), user, amountInMax);

        (uint112 xsdBefore, uint112 wbnbBefore,) = POOL.getReserves();
        vm.startPrank(user);
        XSD.approve(ROUTER, amountInMax);
        IRouterLike(ROUTER).swapXSDForETH(amountOut, amountInMax);
        vm.stopPrank();
        (uint112 xsdAfter, uint112 wbnbAfter,) = POOL.getReserves();

        emit log_named_decimal_uint("honest: user BNB received", user.balance, 18);
        _logReserves("honest: after");
        assertEq(user.balance, amountOut, "user receives its BNB");
        assertEq(XSD.balanceOf(user), 0, "user paid amountInMax XSD");
        assertEq(wbnbAfter, wbnbBefore - amountOut, "pool paid out amountOut WBNB");
        assertEq(xsdAfter, xsdBefore + amountInMax - amountInMax / 10, "burn took a tenth of the user's deposit");
        assertGt(xsdAfter, xsdBefore, "the burn never reaches below the pre-swap XSD reserve");
    }
}
