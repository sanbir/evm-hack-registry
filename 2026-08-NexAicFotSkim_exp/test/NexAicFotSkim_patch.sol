// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

// The PoC's own attack contract (NexAicFotSkimExploit) and constants, reused unchanged.
import "./NexAicFotSkim_exp.sol";

// Patch verification for the NEX/AIC fee-on-transfer skim exploit (BSC, August 2026).
//
// The fix (patch/fix.diff): NEX._transfer returns right after the fee-free
// super._transfer of the isRouter branch, instead of falling through into the final
// super._transfer. A transfer from or to the Pancake router now moves the amount once.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/flatten/nexus_nex.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-NexAicFotSkim_exp --match-path test/NexAicFotSkim_patch.sol -vv

contract NexAicFotSkimPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xae04ae29bdb7ab7eb249d3afa7bc3d37564e8cf9.hex";
    address constant DAO_WALLET = 0x0f7e35653f6A8E09A0865a183B51177e16237CB5;

    IERC20 constant nex = IERC20(NEX);
    IERC20 constant aic = IERC20(AIC);
    IPancakePair constant pair = IPancakePair(NEX_AIC_PAIR);
    IPancakeRouter constant router = IPancakeRouter(PANCAKE_ROUTER);

    address alice = makeAddr("alice");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 113_782_391);
        vm.label(NEX, "NEX");
        vm.label(AIC, "AIC");
        vm.label(NEX_AIC_PAIR, "NEX/AIC Pair");
        vm.label(USDC_AIC_PAIR, "USDC/AIC Pair");
        vm.label(PANCAKE_ROUTER, "Pancake Router");
        vm.label(DAO_WALLET, "NEX dao fee wallet");
    }

    function _applyPatch() internal {
        vm.etch(NEX, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal {
        NexAicFotSkimExploit exploit = new NexAicFotSkimExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();
    }

    /// Control: on the original NEX the attack empties the pair's AIC side and pays ~32.36 BNB.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairAicBefore = aic.balanceOf(NEX_AIC_PAIR);
        uint256 bnbBefore = ATTACKER.balance;
        _attack();
        uint256 profit = ATTACKER.balance - bnbBefore;
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: NEX/AIC pair AIC before", pairAicBefore, 18);
        emit log_named_decimal_uint("vulnerable: NEX/AIC pair AIC after", aic.balanceOf(NEX_AIC_PAIR), 18);
        assertEq(profit, 32_361_267_289_208_020_008, "live-tx profit");
        assertLt(aic.balanceOf(NEX_AIC_PAIR), pairAicBefore / 1000, "pair AIC drained");
    }

    /// Control: on the original NEX a transfer to the router debits the sender twice.
    function test_vulnerable_transferToRouterDebitsTwice() public {
        deal(NEX, alice, 1_000 ether);
        uint256 routerBefore = nex.balanceOf(PANCAKE_ROUTER);
        vm.prank(alice);
        nex.transfer(PANCAKE_ROUTER, 100 ether);
        assertEq(nex.balanceOf(alice), 800 ether, "alice debited 2x");
        assertEq(nex.balanceOf(PANCAKE_ROUTER) - routerBefore, 200 ether, "router credited 2x");
    }

    /// The patched NEX: the same attack reverts (it cannot repay the flash swap) and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairNexBefore = nex.balanceOf(NEX_AIC_PAIR);
        uint256 pairAicBefore = aic.balanceOf(NEX_AIC_PAIR);
        uint256 flashAicBefore = aic.balanceOf(USDC_AIC_PAIR);
        uint256 bnbBefore = ATTACKER.balance;

        NexAicFotSkimExploit exploit = new NexAicFotSkimExploit(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("cannot repay flash"));
        exploit.attack();

        emit log_named_decimal_uint("patched: NEX/AIC pair AIC after", aic.balanceOf(NEX_AIC_PAIR), 18);
        assertEq(ATTACKER.balance, bnbBefore, "attacker gains nothing");
        assertEq(nex.balanceOf(NEX_AIC_PAIR), pairNexBefore, "pair NEX intact");
        assertEq(aic.balanceOf(NEX_AIC_PAIR), pairAicBefore, "pair AIC intact");
        assertEq(aic.balanceOf(USDC_AIC_PAIR), flashAicBefore, "flash pair AIC intact");
    }

    /// Why the attack no longer pays: skim(router) sends only the excess, once, so the
    /// pair keeps its full NEX reserve and sync() changes nothing.
    function test_patched_skimToRouterSendsExcessOnce() public {
        _applyPatch();
        pair.sync();
        (uint112 r0Before, uint112 r1Before,) = pair.getReserves(); // token0 = NEX, token1 = AIC
        assertEq(pair.token0(), NEX);

        deal(NEX, alice, 1_000 ether);
        vm.prank(alice);
        nex.transfer(NEX_AIC_PAIR, 100 ether); // a sell-side transfer: 6% to the dao wallet
        uint256 excess = nex.balanceOf(NEX_AIC_PAIR) - r0Before;
        assertEq(excess, 94 ether, "pair credited after the 6% fee");

        uint256 routerBefore = nex.balanceOf(PANCAKE_ROUTER);
        pair.skim(PANCAKE_ROUTER);
        assertEq(nex.balanceOf(PANCAKE_ROUTER) - routerBefore, excess, "router gets the excess once");
        assertEq(nex.balanceOf(NEX_AIC_PAIR), r0Before, "pair NEX back to its reserve");

        pair.sync();
        (uint112 r0After, uint112 r1After,) = pair.getReserves();
        assertEq(r0After, r0Before, "NEX reserve unchanged");
        assertEq(r1After, r1Before, "AIC reserve unchanged");
    }

    /// Honest users: a transfer to the router moves exactly the amount, and a sell through the
    /// router still charges the 6% dao fee once and pays out AIC.
    function test_patched_transfersAndSellStillWork() public {
        _applyPatch();
        deal(NEX, alice, 1_000 ether);

        uint256 routerBefore = nex.balanceOf(PANCAKE_ROUTER);
        vm.prank(alice);
        nex.transfer(PANCAKE_ROUTER, 100 ether);
        assertEq(nex.balanceOf(alice), 900 ether, "alice debited once");
        assertEq(nex.balanceOf(PANCAKE_ROUTER) - routerBefore, 100 ether, "router credited once");

        uint256 daoBefore = nex.balanceOf(DAO_WALLET);
        uint256 pairNexBefore = nex.balanceOf(NEX_AIC_PAIR);
        uint256 aliceAicBefore = aic.balanceOf(alice);
        address[] memory path = new address[](2);
        path[0] = NEX;
        path[1] = AIC;
        vm.startPrank(alice);
        nex.approve(PANCAKE_ROUTER, 500 ether);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(500 ether, 0, path, alice, block.timestamp);
        vm.stopPrank();

        assertEq(nex.balanceOf(alice), 400 ether, "alice sold 500 NEX");
        assertEq(nex.balanceOf(DAO_WALLET) - daoBefore, 30 ether, "6% dao fee");
        assertEq(nex.balanceOf(NEX_AIC_PAIR) - pairNexBefore, 470 ether, "pair receives 94%");
        assertGt(aic.balanceOf(alice) - aliceAicBefore, 0, "alice receives AIC");
    }
}
