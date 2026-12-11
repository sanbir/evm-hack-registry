// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {XSTExploit} from "./XST_exp.sol";

// Patch verification for the XSTABLE.PROTOCOL (XST) skim() mint exploit (Aug 2022).
//
// The fix (patch/fix.diff): XStable2._getTxType() treats a transfer out of a supported
// pool as a buy (txType 1, expansion mint) only when it draws on the pool's stored XST
// reserve, i.e. when it is a swap output. UniswapV2Pair.skim() only hands out the surplus
// above the reserve, so it becomes a plain move (txType 3): no mint, no rebase.
//
// patch/runtime/<address>.hex is the patched XST2.sol compiled with the on-chain
// contract's exact settings (v0.6.12, 2000 runs, byzantium); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs
// in "Patched" mode. XST is an AdminUpgradeabilityProxy, so the patch is etched over the
// XStable2 implementation the proxy delegates to.
//
// Run: _shared/run_poc.sh 2022-08-XST_exp --match-path test/XST_patch.sol -vv

interface IXST {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IWETH9 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function deposit() external payable;
}

interface IPair {
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function getReserves() external view returns (uint112, uint112, uint32);
    function skim(address to) external;
    function sync() external;
}

contract XSTPatchTest is Test {
    IXST constant XST = IXST(0x91383A15C391c142b80045D8b4730C1c37ac0378); // proxy
    address constant XSTABLE2_IMPL = 0xb276647E70CB3b81a1cA302Cf8DE280fF0cE5799;
    IWETH9 constant WETH = IWETH9(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IPair constant PAIR = IPair(0x694f8F9E0ec188f528d6354fdd0e47DcA79B6f2C); // XST/WETH, token0 = XST
    address constant ATTACKER = 0x00000000000000000000000000000000DeaDBeef; // XSTExploit's profit receiver
    string constant PATCHED_RUNTIME = "patch/runtime/0xb276647e70cb3b81a1ca302cf8de280ff0ce5799.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 15_310_016);
        vm.label(address(XST), "XST");
        vm.label(XSTABLE2_IMPL, "XStable2");
        vm.label(address(PAIR), "XST/WETH pair");
    }

    function _applyPatch() internal {
        vm.etch(XSTABLE2_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Honest buy through the pair: send WETH in, take the constant-product XST amount out.
    function _buy(address buyer, uint256 wethIn) internal returns (uint256 xstOut) {
        vm.deal(buyer, wethIn);
        vm.startPrank(buyer);
        WETH.deposit{value: wethIn}();
        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        uint256 inWithFee = wethIn * 997;
        xstOut = (inWithFee * r0) / (uint256(r1) * 1000 + inWithFee);
        WETH.transfer(address(PAIR), wethIn);
        PAIR.swap(xstOut, 0, buyer, "");
        vm.stopPrank();
    }

    /// Control: on the original code the same exploit drains the pool's WETH.
    function test_vulnerable_skimMintDrainsPool() public {
        uint256 pairWethBefore = WETH.balanceOf(address(PAIR));
        uint256 supplyBefore = XST.totalSupply();
        XSTExploit exploit = new XSTExploit();
        exploit.run();
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", WETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH after", WETH.balanceOf(address(PAIR)), 18);
        emit log_named_decimal_uint("vulnerable: XST totalSupply before", supplyBefore, 9);
        emit log_named_decimal_uint("vulnerable: XST totalSupply after", XST.totalSupply(), 9);
        assertGt(WETH.balanceOf(ATTACKER), 26 ether, "vulnerable XST: attacker profits ~27 WETH");
        assertLt(WETH.balanceOf(address(PAIR)), pairWethBefore - 26 ether, "vulnerable XST: pool WETH drained");
    }

    /// The patched token: the same exploit reverts and the pool keeps its WETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWethBefore = WETH.balanceOf(address(PAIR));
        uint256 pairXstBefore = XST.balanceOf(address(PAIR));
        uint256 supplyBefore = XST.totalSupply();
        XSTExploit exploit = new XSTExploit();
        vm.expectRevert(bytes("UniswapV2: K"));
        exploit.run();
        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pair WETH after", WETH.balanceOf(address(PAIR)), 18);
        assertEq(WETH.balanceOf(ATTACKER), 0, "attacker gets nothing");
        assertEq(WETH.balanceOf(address(PAIR)), pairWethBefore, "pool keeps its WETH");
        assertEq(XST.balanceOf(address(PAIR)), pairXstBefore, "pool keeps its XST");
        assertEq(XST.totalSupply(), supplyBefore, "no XST minted");
    }

    /// The patched mechanism, step by step: skim() of a surplus no longer mints, so
    /// repeated skim(pair) leaves supply and the pair's balance unchanged.
    function test_patched_skimNoLongerMints() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 got = _buy(user, 1 ether);
        PAIR.sync();

        // Donate a slice back to the pair (a sell: burn + fee), creating a skimmable surplus.
        vm.prank(user);
        XST.transfer(address(PAIR), got / 8);
        (uint112 r0,,) = PAIR.getReserves();
        uint256 surplus = XST.balanceOf(address(PAIR)) - r0;
        assertGt(surplus, 0, "surplus to skim");

        uint256 supplyBefore = XST.totalSupply();
        uint256 pairBalBefore = XST.balanceOf(address(PAIR));
        for (uint256 i = 0; i < 15; ++i) {
            PAIR.skim(address(PAIR));
        }
        assertEq(XST.totalSupply(), supplyBefore, "skim(pair) x15 mints nothing");
        assertEq(XST.balanceOf(address(PAIR)), pairBalBefore, "pair balance unchanged");

        address skimmer = makeAddr("skimmer");
        PAIR.skim(skimmer);
        assertEq(XST.balanceOf(skimmer), surplus, "skim pays out exactly the surplus");
        assertEq(XST.totalSupply(), supplyBefore, "skim(to) mints nothing");
        assertEq(XST.balanceOf(address(PAIR)), r0, "pair back at its reserve");
    }

    /// A real buy through the pool is still a buy: the buyer gets the swap output and the
    /// expansion mint still runs (total supply grows), exactly as on the original code.
    function test_patched_buyStillMints() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        uint256 supplyBefore = XST.totalSupply();
        uint256 xstOut = _buy(buyer, 1 ether);
        emit log_named_decimal_uint("patched: XST bought for 1 WETH", xstOut, 9);
        emit log_named_decimal_uint("patched: XST minted by the buy", XST.totalSupply() - supplyBefore, 9);
        assertGe(XST.balanceOf(buyer), xstOut, "buyer receives the swap output");
        assertGt(XST.totalSupply(), supplyBefore, "buy still triggers the expansion mint");
    }
}
