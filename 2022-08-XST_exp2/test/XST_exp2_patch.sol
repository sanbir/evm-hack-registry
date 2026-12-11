// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {XSTExploit2} from "./XST_exp2.sol";

// Patch verification for the XSTABLE.PROTOCOL (XST) skim() mint exploit (Aug 2022).
//
// The fix (patch/fix.diff): XStable2 only treats a transfer out of a supported pool as a
// "buy" (expansion mint) for the XST that the transfer takes out of the pool's Uniswap
// reserve. skim() only pays out the surplus above the reserve, so it is now a plain
// transfer: no mint, no incentive, no rebase. The patched runtime in
// patch/runtime/<address>.hex is the patched XST2.sol compiled with the on-chain
// contract's exact settings (solc 0.6.12, optimizer 2000 runs); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode. The XST proxy delegatecalls into that logic address.
//
// Run: _shared/run_poc.sh 2022-08-XST_exp2 --match-path test/XST_exp2_patch.sol -vv

interface IXST {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IPair {
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function getReserves() external view returns (uint112, uint112, uint32);
    function skim(address to) external;
}

interface IWETH9 {
    function deposit() external payable;
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

contract XSTPatchTest is Test {
    IXST constant XST = IXST(0x91383A15C391c142b80045D8b4730C1c37ac0378); // proxy
    address constant LOGIC = 0xb276647E70CB3b81a1cA302Cf8DE280fF0cE5799; // XStable2 (etched)
    IPair constant PAIR = IPair(0x694f8F9E0ec188f528d6354fdd0e47DcA79B6f2C); // XST/WETH, token0 = XST
    IWETH9 constant WETH = IWETH9(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address constant ATTACKER = 0x00000000000000000000000000000000DeaDBeef; // XSTExploit2 forwards profit here
    string constant PATCHED_RUNTIME = "patch/runtime/0xb276647e70cb3b81a1ca302cf8de280ff0ce5799.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 15_310_016);
        vm.label(address(XST), "XST (proxy)");
        vm.label(LOGIC, "XStable2");
        vm.label(address(PAIR), "XST/WETH pair");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// An honest buy: send WETH to the pair and swap out the quoted XST.
    function _buy(address buyer, uint256 wethIn) internal returns (uint256 xstOut) {
        vm.deal(buyer, wethIn);
        vm.startPrank(buyer);
        WETH.deposit{value: wethIn}();
        (uint256 r0, uint256 r1,) = PAIR.getReserves(); // r0: XST, r1: WETH
        xstOut = wethIn * 997 * r0 / (r1 * 1000 + wethIn * 997);
        WETH.transfer(address(PAIR), wethIn);
        PAIR.swap(xstOut, 0, buyer, "");
        vm.stopPrank();
    }

    /// Control: on the original logic the 15 skim(pair) calls mint XST into the pool and the
    /// attacker clears ~27.13 WETH; the pool loses most of its WETH.
    function test_vulnerable_skimMintDrainsPool() public {
        uint256 poolBefore = WETH.balanceOf(address(PAIR));
        uint256 supplyBefore = XST.totalSupply();
        XSTExploit2 exploit = new XSTExploit2();
        exploit.run();
        uint256 profit = WETH.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH after", WETH.balanceOf(address(PAIR)), 18);
        emit log_named_decimal_uint("vulnerable: XST totalSupply before", supplyBefore, 9);
        emit log_named_decimal_uint("vulnerable: XST totalSupply after", XST.totalSupply(), 9);
        assertGt(profit, 27 ether, "vulnerable XST should pay out ~27.13 WETH");
    }

    /// Patched: skim() no longer mints, the dump returns less WETH than the flash loan costs,
    /// so the repayment reverts and the whole attack unwinds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = WETH.balanceOf(address(PAIR));
        uint256 pairXstBefore = XST.balanceOf(address(PAIR));
        uint256 supplyBefore = XST.totalSupply();
        XSTExploit2 exploit = new XSTExploit2();
        vm.expectRevert(bytes("")); // WETH9.transfer: the attacker cannot repay 78.23 WETH
        exploit.run();
        emit log_named_decimal_uint("patched: attacker WETH profit", WETH.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pool WETH after", WETH.balanceOf(address(PAIR)), 18);
        assertEq(WETH.balanceOf(ATTACKER), 0, "attacker gets nothing");
        assertEq(WETH.balanceOf(address(PAIR)), poolBefore, "pool keeps its WETH");
        assertEq(XST.balanceOf(address(PAIR)), pairXstBefore, "pool keeps its XST");
        assertEq(XST.totalSupply(), supplyBefore, "no XST minted");
    }

    /// Patched: skim() is a plain transfer. Skimming a donation back into the pool changes
    /// nothing, and skimming it out pays exactly the surplus, with no mint.
    function test_patched_skimMintsNothing() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 bought = _buy(alice, 1 ether);
        uint256 held = XST.balanceOf(alice);
        assertGe(held, bought, "buyer received the XST it swapped for");

        vm.prank(alice);
        XST.transfer(address(PAIR), held / 2); // donation (a sell: fees are taken as before)
        uint256 supply = XST.totalSupply();
        uint256 pairBal = XST.balanceOf(address(PAIR));
        (uint256 r0,,) = PAIR.getReserves();
        uint256 surplus = pairBal - r0;
        assertGt(surplus, 0, "the donation sits above the reserve");

        for (uint256 i = 0; i < 15; i++) {
            PAIR.skim(address(PAIR));
        }
        assertEq(XST.totalSupply(), supply, "skim(pair) mints nothing");
        assertEq(XST.balanceOf(address(PAIR)), pairBal, "skim(pair) leaves the pool balance unchanged");

        address bob = makeAddr("bob");
        PAIR.skim(bob);
        emit log_named_decimal_uint("patched: surplus skimmed to bob (XST)", XST.balanceOf(bob), 9);
        assertEq(XST.balanceOf(bob), surplus, "skim pays exactly the surplus");
        assertEq(XST.totalSupply(), supply, "skim(bob) mints nothing");
    }

    /// Patched: a genuine buy out of the reserve is still a buy: it mints the same expansion
    /// as the original code, to the same balances; selling back still works.
    function test_patched_honestBuyUnchanged() public {
        address alice = makeAddr("alice");
        uint256 snap = vm.snapshotState();
        _buy(alice, 1 ether);
        uint256 vulnSupply = XST.totalSupply();
        uint256 vulnAlice = XST.balanceOf(alice);
        uint256 vulnPair = XST.balanceOf(address(PAIR));
        vm.revertToState(snap);

        _applyPatch();
        uint256 supplyBefore = XST.totalSupply();
        _buy(alice, 1 ether);
        emit log_named_decimal_uint("patched: XST minted by a 1 WETH buy", XST.totalSupply() - supplyBefore, 9);
        emit log_named_decimal_uint("patched: alice XST after the buy", XST.balanceOf(alice), 9);
        assertGt(XST.totalSupply(), supplyBefore, "a real buy still expands supply");
        assertEq(XST.totalSupply(), vulnSupply, "same mint as the original code");
        assertEq(XST.balanceOf(alice), vulnAlice, "same buyer balance as the original code");
        assertEq(XST.balanceOf(address(PAIR)), vulnPair, "same pool balance as the original code");

        // Sell it back: transfer to the pool (sell fees apply) and swap WETH out.
        uint256 amt = XST.balanceOf(alice);
        vm.startPrank(alice);
        XST.transfer(address(PAIR), amt);
        (uint256 r0, uint256 r1,) = PAIR.getReserves();
        uint256 inXst = XST.balanceOf(address(PAIR)) - r0;
        uint256 wethOut = inXst * 997 * r1 / (r0 * 1000 + inXst * 997);
        PAIR.swap(0, wethOut, alice, "");
        vm.stopPrank();
        emit log_named_decimal_uint("patched: alice WETH after selling back", WETH.balanceOf(alice), 18);
        assertGt(WETH.balanceOf(alice), 0.9 ether, "sell returns ~the WETH paid, minus fees");
    }
}
