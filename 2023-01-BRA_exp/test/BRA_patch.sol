// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import "forge-std/Test.sol";
import "./BRA_exp.sol"; // the PoC's Exploit contract (and interface.sol)

// Patch verification for the BRA token (Jan 2023) double-tax / skim() drain.
//
// The fix (patch/fix.diff): in BRAToken._transfer() the sell-tax `if` becomes `else if`,
// so a transfer is taxed as a buy OR as a sell, never both. On a pair -> pair transfer
// (skim(pair)) only one tax is credited, and it is the one subtracted from finalAmount,
// so the pair's BRA balance no longer grows.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-01-BRA_exp --match-path test/BRA_patch.sol -vv

contract BRAPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x449fea37d339a11efe1b181e5d5462464bba3752.hex";

    WBNB constant wbnb = WBNB(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IERC20 constant usdt = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant bra = IERC20(0x449FEA37d339a11EfE1B181e5D5462464bBa3752);
    IPancakePair constant pair = IPancakePair(0x8F4BA1832611f0c364dE7114bbff92ba676AdF0E);
    IPancakeRouter constant router = IPancakeRouter(payable(0x10ED43C718714eb63d5aA57B78B54704E256024E));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 24_655_771);
        vm.label(address(bra), "BRA");
        vm.label(address(pair), "BRA/USDT pair");
    }

    function _applyPatch() internal {
        vm.etch(address(bra), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already has code at this test contract's first CREATE address (the PoC's
    /// own Exploit address), so a plain `new Exploit()` hits CreateCollision. Use CREATE2.
    function _deployExploit() internal returns (Exploit) {
        return new Exploit{salt: bytes32(uint256(0xb7a))}();
    }

    function _reserves() internal view returns (uint256 r0, uint256 r1) {
        (uint112 a, uint112 b,) = pair.getReserves();
        (r0, r1) = (uint256(a), uint256(b));
    }

    /// Control: on the original code the PoC's attack drains the pair's USDT.
    function test_vulnerable_skimLoopDrainsPair() public {
        uint256 usdtBefore = usdt.balanceOf(address(pair));
        Exploit exploit = _deployExploit();
        exploit.go();
        uint256 profit = wbnb.balanceOf(address(this));
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", usdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", usdt.balanceOf(address(pair)), 18);
        assertGt(profit, 600 ether, "vulnerable BRA should be drained");
        assertLt(usdt.balanceOf(address(pair)), usdtBefore / 10, "pair should lose >90% of its USDT");
    }

    /// The patched token: the same attack reverts at the PoC's own profit check and the pair keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairBraBefore = bra.balanceOf(address(pair));
        uint256 pairUsdtBefore = usdt.balanceOf(address(pair));
        (uint256 r0Before, uint256 r1Before) = _reserves();
        uint256 supplyBefore = bra.totalSupply();

        Exploit exploit = _deployExploit();
        vm.expectRevert(stdError.assertionError); // assert(address(this).balance >= baseAmount)
        exploit.go();

        (uint256 r0After, uint256 r1After) = _reserves();
        emit log_named_decimal_uint("patched: attacker WBNB", wbnb.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("patched: pair USDT after", usdt.balanceOf(address(pair)), 18);
        assertEq(wbnb.balanceOf(address(this)), 0, "attacker gains nothing");
        assertEq(bra.balanceOf(address(pair)), pairBraBefore, "pair BRA unchanged");
        assertEq(usdt.balanceOf(address(pair)), pairUsdtBefore, "pair USDT unchanged");
        assertEq(r0After, r0Before, "reserve0 unchanged");
        assertEq(r1After, r1Before, "reserve1 unchanged");
        assertEq(bra.totalSupply(), supplyBefore, "supply unchanged");
    }

    /// Root cause, isolated: a pair -> pair transfer (skim(pair)) no longer mints BRA into the pair.
    function test_patched_selfSkimDoesNotMint() public {
        // Seed a skimmable surplus the honest way: buy BRA, then send it to the pair.
        address user = makeAddr("user");
        vm.deal(user, 10 ether);
        address[] memory path = new address[](3);
        path[0] = address(wbnb);
        path[1] = address(usdt);
        path[2] = address(bra);
        vm.prank(user);
        router.swapExactETHForTokens{value: 10 ether}(1, path, user, block.timestamp);
        uint256 seed = bra.balanceOf(user);
        vm.prank(user);
        bra.transfer(address(pair), seed);

        uint256 snap = vm.snapshotState();
        // Original code: every skim(pair) grows the pair's BRA balance by ~3% of the surplus.
        uint256 before = bra.balanceOf(address(pair));
        pair.skim(address(pair));
        uint256 grownVulnerable = bra.balanceOf(address(pair)) - before;
        emit log_named_decimal_uint("vulnerable: BRA minted by one skim(pair)", grownVulnerable, 18);
        assertGt(grownVulnerable, 0, "control: original code mints on skim(pair)");
        vm.revertToState(snap);

        _applyPatch();
        before = bra.balanceOf(address(pair));
        for (uint256 i; i < 10; ++i) pair.skim(address(pair));
        emit log_named_decimal_uint("patched: pair BRA change after 10x skim(pair)", bra.balanceOf(address(pair)) - before, 18);
        assertEq(bra.balanceOf(address(pair)), before, "patched: skim(pair) mints nothing");
    }

    /// The patch keeps BRA working: buys and sells are still taxed 3% once, wallet transfers are not taxed.
    function test_patched_buySellAndTransferStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 10 ether);

        // Buy: the pair sends `out`, alice receives out - 3%, the 3% goes to BuyTaxTo.
        address[] memory path = new address[](3);
        path[0] = address(wbnb);
        path[1] = address(usdt);
        path[2] = address(bra);
        vm.prank(alice);
        uint256[] memory amounts = router.swapExactETHForTokens{value: 10 ether}(1, path, alice, block.timestamp);
        uint256 out = amounts[2];
        uint256 bought = bra.balanceOf(alice);
        emit log_named_decimal_uint("patched: BRA bought (net of 3% buy tax)", bought, 18);
        assertEq(bought, out - (out / 10000) * 300, "buy taxed 3% once");

        // Wallet-to-wallet transfer: no tax.
        vm.prank(alice);
        bra.transfer(bob, 100 ether);
        assertEq(bra.balanceOf(bob), 100 ether, "plain transfer untaxed");

        // Sell: the pair receives the full amount (97% + 3% sell tax to the pair), alice gets USDT.
        uint256 sellAmount = bra.balanceOf(alice);
        uint256 pairBraBefore = bra.balanceOf(address(pair));
        address[] memory sellPath = new address[](2);
        sellPath[0] = address(bra);
        sellPath[1] = address(usdt);
        vm.startPrank(alice);
        bra.approve(address(router), sellAmount);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(sellAmount, 1, sellPath, alice, block.timestamp);
        vm.stopPrank();
        emit log_named_decimal_uint("patched: USDT from selling", usdt.balanceOf(alice), 18);
        assertEq(bra.balanceOf(alice), 0, "all BRA sold");
        assertEq(bra.balanceOf(address(pair)), pairBraBefore + sellAmount, "pair got the sold BRA (net + sell tax)");
        assertGt(usdt.balanceOf(alice), 0, "seller paid in USDT");
    }
}
