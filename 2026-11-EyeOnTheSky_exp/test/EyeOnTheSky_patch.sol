// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

// Patch verification for the EyeOnTheSky (Nov 2026) burn unit mismatch.
//
// The fix (patch/fix.diff): _burn() reads its argument as token units, converts it to
// reflection units at the current rate, and takes that reflection amount off both the
// burner's _rOwned and _rTotal while _tTotal drops by the token amount (and _tOwned for
// an excluded burner). The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/Token.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-11-EyeOnTheSky_exp -vv

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function sync() external;
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function token0() external view returns (address);
}

interface IEos {
    function burn(uint256 value) external;
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

contract EyeOnTheSkyPatchTest is Test {
    IEos constant EOS = IEos(0x6B9Fb752ac6b37C20E975B2f5fFB38806Be16a7E);
    IPair constant PAIR = IPair(0x8835E92544313ABdBd80d3Fcd09239c7ddFC4b36);
    IERC20 constant WBNB = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    address constant HOLDER = 0xC716052513EE76914F63d1cB983C881b6f6090a7;
    uint256 constant FIRST_BURN = 692849680681943412647198;
    uint256 constant SECOND_BURN = 3;
    string constant PATCHED_RUNTIME = "patch/runtime/0x6b9fb752ac6b37c20e975b2f5ffb38806be16a7e.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 136_510_890);
        vm.label(address(EOS), "EyeOnTheSky");
        vm.label(address(PAIR), "EOS/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(address(EOS), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The receipt's sequence: burn, sync, burn 3, swap out all but 1 wei of WBNB.
    function _attack() internal {
        vm.prank(HOLDER);
        EOS.burn(FIRST_BURN);
        PAIR.sync();
        vm.prank(HOLDER);
        EOS.burn(SECOND_BURN);
        (, uint112 r1,) = PAIR.getReserves();
        PAIR.swap(0, uint256(r1) - 1, address(this), "");
    }

    /// Control: on the original code the same calls empty the pair's WBNB.
    function test_vulnerable_burnsDrainPairWBNB() public {
        uint256 poolBefore = WBNB.balanceOf(address(PAIR));
        _attack();
        uint256 gained = WBNB.balanceOf(address(this));
        console.log("vulnerable: WBNB received", gained);
        console.log("vulnerable: pair WBNB left", WBNB.balanceOf(address(PAIR)));
        assertEq(gained, 124_702_548_070_145_220_571, "not the published amount");
        assertEq(WBNB.balanceOf(address(PAIR)), poolBefore - gained);
    }

    /// The patched token: the reflection-sized burn reverts, the pair's balance never
    /// collapses, and the same swap finds no input.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = WBNB.balanceOf(address(PAIR));
        uint256 pairTokensBefore = EOS.balanceOf(address(PAIR));
        uint256 supplyBefore = EOS.totalSupply();
        console.log("patched: holder token balance", EOS.balanceOf(HOLDER));
        console.log("patched: pair token balance before", pairTokensBefore);

        // Step 1: the reflection-sized burn now fails its balance check (bare require).
        vm.prank(HOLDER);
        vm.expectRevert(bytes(""));
        EOS.burn(FIRST_BURN);
        assertEq(EOS.totalSupply(), supplyBefore, "supply unchanged");
        assertEq(EOS.balanceOf(address(PAIR)), pairTokensBefore, "pair balance unchanged");

        // Step 2: sync stores the real balance, not 1.
        PAIR.sync();
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        console.log("patched: reserve0 after sync", uint256(r0));
        assertEq(uint256(r0), pairTokensBefore, "reserve is the real balance");

        // Step 3: burn(3) is an honest 3-unit burn; the pair's reported balance stays put.
        vm.prank(HOLDER);
        EOS.burn(SECOND_BURN);
        console.log("patched: pair token balance after burn(3)", EOS.balanceOf(address(PAIR)));
        assertEq(EOS.balanceOf(address(PAIR)), uint256(r0), "no balance gap");
        assertEq(EOS.totalSupply(), supplyBefore - SECOND_BURN, "supply fell by 3 units");

        // Step 4: the same swap reverts; no WBNB leaves the pair.
        vm.expectRevert(bytes("Pancake: INSUFFICIENT_INPUT_AMOUNT"));
        PAIR.swap(0, uint256(r1) - 1, address(this), "");
        assertEq(WBNB.balanceOf(address(this)), 0, "attacker got no WBNB");
        assertEq(WBNB.balanceOf(address(PAIR)), poolBefore, "pair keeps its WBNB");
        console.log("patched: pair WBNB kept", WBNB.balanceOf(address(PAIR)));
    }

    /// An honest holder burns half of their real token balance: their balance and the
    /// supply drop by the burned amount, and nobody else's balance (here the pair's) moves.
    /// The receipt's holder is used as the honest burner: it holds 66462928506961545 units.
    function test_patched_burnReducesOnlyBurnerAndSupply() public {
        _applyPatch();
        uint256 holderBal = EOS.balanceOf(HOLDER);
        assertGt(holderBal, 0, "holder has tokens");

        uint256 burnAmount = holderBal / 2;
        uint256 supplyBefore = EOS.totalSupply();
        uint256 pairBefore = EOS.balanceOf(address(PAIR));

        vm.prank(HOLDER);
        EOS.burn(burnAmount);

        console.log("holder balance before", holderBal);
        console.log("holder burned", burnAmount);
        console.log("holder balance after", EOS.balanceOf(HOLDER));
        console.log("supply drop", supplyBefore - EOS.totalSupply());
        assertEq(EOS.totalSupply(), supplyBefore - burnAmount, "supply drops by the burn");
        assertApproxEqAbs(EOS.balanceOf(HOLDER), holderBal - burnAmount, 1, "holder loses the burn");
        assertApproxEqAbs(EOS.balanceOf(address(PAIR)), pairBefore, 1, "pair balance unchanged");

        // Burning more than you hold reverts.
        uint256 left = EOS.balanceOf(HOLDER);
        vm.prank(HOLDER);
        vm.expectRevert(bytes(""));
        EOS.burn(left + 2);

        // Burning exactly the rest works and leaves the holder with (at most) dust.
        vm.prank(HOLDER);
        EOS.burn(left);
        assertLe(EOS.balanceOf(HOLDER), 1, "holder burned everything");
        assertApproxEqAbs(EOS.balanceOf(address(PAIR)), pairBefore, 1, "pair balance still unchanged");
    }
}
