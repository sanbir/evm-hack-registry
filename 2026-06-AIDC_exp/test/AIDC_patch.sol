// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./AIDC_exp.sol";

// Patch verification for the AIDC (Jun 2026) sell-burn pair drain.
//
// The fix (patch/fix.diff): _sellTransfer() burns the 30% sell burn out of the SELLER's
// transfer (super._update(from, deadWallet, burnAmount)) and sends only the rest to the
// pair, instead of booking it in accumulatedBurnAmount, which _executeAccumulatedBurn()
// later burned out of the AIDC/WBNB pair and sync()ed. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-AIDC_exp --match-path test/AIDC_patch.sol -vv

interface IAIDC {
    function accumulatedBurnAmount() external view returns (uint256);
    function deadWallet() external view returns (address);
    function whitelist(address) external view returns (bool);
}

contract AIDCPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x5021d71859f81b4c905b573591db8f9cc4a0c6fe.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(AIDC, "AIDCToken");
        vm.label(AIDC_WBNB_PAIR, "AIDC/WBNB Pair");
    }

    function _applyPatch() internal {
        vm.etch(AIDC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's pre-attack setup (test/AIDC_exp.sol steps 1-2): claim the reward, seed the exploit.
    function _setupExploit() internal returns (AIDCExploit exploit) {
        // CREATE2: the fork state already has code at this test contract's first CREATE address
        exploit = new AIDCExploit{salt: bytes32(uint256(0xA1DC))}();
        vm.deal(ATTACKER, 1 ether);
        vm.prank(ATTACKER, ATTACKER);
        (bool ok,) = AIDC.call{value: AIDC_REWARD_CLAIM_DUST}("");
        require(ok, "AIDC reward claim failed");
        uint256 claimed = IERC20(AIDC).balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        IERC20(AIDC).transfer(address(exploit), claimed);
    }

    /// Control: on the original code the same attack drains the pair's WBNB.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairWbnbBefore = IERC20(WBNB_TOKEN).balanceOf(AIDC_WBNB_PAIR);
        AIDCExploit exploit = _setupExploit();
        exploit.start();
        uint256 profit = IERC20(WBNB_TOKEN).balanceOf(ATTACKER);
        uint256 pairWbnbAfter = IERC20(WBNB_TOKEN).balanceOf(AIDC_WBNB_PAIR);
        emit log_named_decimal_uint("vulnerable: attacker WBNB", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", pairWbnbAfter, 18);
        assertGt(profit, 200 ether, "vulnerable AIDC should be exploited");
        assertLt(pairWbnbAfter, 1 ether, "pair WBNB drained");
    }

    /// Patched: the same attack cannot repay its flash loan, reverts, and the pair keeps its WBNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWbnbBefore = IERC20(WBNB_TOKEN).balanceOf(AIDC_WBNB_PAIR);
        uint256 pairAidcBefore = IERC20(AIDC).balanceOf(AIDC_WBNB_PAIR);
        AIDCExploit exploit = _setupExploit();

        vm.expectRevert();
        exploit.start();

        emit log_named_decimal_uint("patched: attacker WBNB", IERC20(WBNB_TOKEN).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pair WBNB", IERC20(WBNB_TOKEN).balanceOf(AIDC_WBNB_PAIR), 18);
        assertEq(IERC20(WBNB_TOKEN).balanceOf(ATTACKER), 0, "attacker gets no WBNB");
        assertEq(IERC20(WBNB_TOKEN).balanceOf(AIDC_WBNB_PAIR), pairWbnbBefore, "pair keeps its WBNB");
        assertEq(IERC20(AIDC).balanceOf(AIDC_WBNB_PAIR), pairAidcBefore, "pair keeps its AIDC");
    }

    /// Patched: the attack's core step no longer works. A sell books no burn debt against the
    /// pair, and the ordinary transfer that used to settle it leaves the pair's reserves alone.
    function test_patched_sellBurnsFromSellerNotPair() public {
        _applyPatch();
        // settle any burn debt booked by sells before the patch (legacy state), as the first
        // ordinary transfer would do anyway
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(AIDC, alice, 10_000 ether);
        vm.prank(alice);
        IERC20(AIDC).transfer(bob, 1 ether);
        assertEq(IAIDC(AIDC).accumulatedBurnAmount(), 0, "legacy debt settled");

        address dead = IAIDC(AIDC).deadWallet();
        uint256 deadBefore = IERC20(AIDC).balanceOf(dead);
        uint256 pairBefore = IERC20(AIDC).balanceOf(AIDC_WBNB_PAIR);
        uint256 sold = 1000 ether;

        // sell straight into the pair, as the exploit's helpers do
        vm.prank(alice);
        IERC20(AIDC).transfer(AIDC_WBNB_PAIR, sold);
        assertEq(IAIDC(AIDC).accumulatedBurnAmount(), 0, "no burn debt booked against the pair");
        assertEq(IERC20(AIDC).balanceOf(dead) - deadBefore, sold * 3000 / 10_000, "30% burned from the seller");
        assertEq(IERC20(AIDC).balanceOf(AIDC_WBNB_PAIR) - pairBefore, sold * 6000 / 10_000, "pair gets 60%");
        assertEq(IERC20(AIDC).balanceOf(alice), 10_000 ether - 1 ether - sold, "seller pays exactly `sold`");

        // an ordinary transfer no longer burns anything out of the pair
        IPancakePair(AIDC_WBNB_PAIR).sync();
        (uint112 r0Before, uint112 r1Before,) = IPancakePair(AIDC_WBNB_PAIR).getReserves();
        vm.prank(alice);
        IERC20(AIDC).transfer(bob, 1 ether);
        (uint112 r0After, uint112 r1After,) = IPancakePair(AIDC_WBNB_PAIR).getReserves();
        assertEq(r0After, r0Before, "AIDC reserve untouched");
        assertEq(r1After, r1Before, "WBNB reserve untouched");
    }

    /// Patched: an honest holder can still sell AIDC for BNB through the router.
    function test_patched_routerSellStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(AIDC, alice, 1000 ether);
        uint256 deadBefore = IERC20(AIDC).balanceOf(IAIDC(AIDC).deadWallet());

        address[] memory route = new address[](2);
        route[0] = AIDC;
        route[1] = WBNB_TOKEN;
        vm.startPrank(alice);
        IERC20(AIDC).approve(PANCAKE_V2_ROUTER, type(uint256).max);
        IUniswapV2Router(PANCAKE_V2_ROUTER)
            .swapExactTokensForETHSupportingFeeOnTransferTokens(1000 ether, 0, route, alice, block.timestamp);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: BNB received for 1000 AIDC", alice.balance, 18);
        assertGt(alice.balance, 0, "seller received BNB");
        assertEq(IERC20(AIDC).balanceOf(alice), 0, "seller spent exactly 1000 AIDC");
        assertGe(IERC20(AIDC).balanceOf(IAIDC(AIDC).deadWallet()) - deadBefore, 300 ether, "30% burned");
    }
}
