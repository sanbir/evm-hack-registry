// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-09-Kub_Split.sol"; // KubSplitExploit (the Playground's copy of the attack) + interface.sol

// Patch verification for the Split (KUB) exploit, BSC, Sep 2023.
//
// The fix (patch/fix.diff): when setSplit() performs a split it now applies it to the
// pool it syncs (LP) and to the pool it reads the price from (fistLP) BEFORE calling
// sync(). The pool's Split balance doubles with everyone else's, so its reserves and
// getTokenPrice() halve and the split cannot fire again on the next transfer. Before the
// fix the pool's balance was only doubled lazily on its next transfer, so the price read
// stayed above the 100 USDT threshold and every transfer, even transfer(self, 0),
// doubled the supply and every touched balance again.
//
// patch/runtime/<split>.hex is the patched source (patch/src/Split.sol) compiled by
// patch/build-runtime.py with the on-chain settings (solc 0.8.4, optimizer 200 runs),
// after it checks that the verified source reproduces the deployed runtime.
//
// Run offline: _shared/run_poc.sh 2023-09-Kub_Split_exp --match-path test/Kub_Split_patch.sol -vv

interface ISplitView is IERC20 {
    function allSp() external view returns (uint256); // number of splits applied to totalSupply
}

contract KubSplitPatchTest is Test {
    address constant SPLIT = 0xc98E183D2e975F0567115CB13AF893F0E3c0d0bD;
    string constant PATCHED_RUNTIME = "patch/runtime/0xc98e183d2e975f0567115cb13af893f0e3c0d0bd.hex";

    IERC20 constant BUSDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant KUB = IERC20(0x808602d91e58f2d58D7C09306044b88234ab4628);
    IERC20 constant FAKE_USDC = IERC20(0xa88D48a4c6D8dD6a166A71CC159A2c588Fa882BB);
    Uni_Pair_V2 constant KUB_SPLIT = Uni_Pair_V2(0x16bF07CC3b84c6C2F97c32a6C66aEB726AbfC570);
    Uni_Pair_V2 constant BUSDT_SPLIT = Uni_Pair_V2(0xe4D038DE672e226877Db8FA2670C5ba9778155fF);
    Uni_Router_V2 constant ROUTER = Uni_Router_V2(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address constant EXPLOITER = 0x7Ccf451D3c48C8bb747f42F29A0CdE4209FF863e;
    // CREATE2 address of the fakeUSDC/Split pair the attack creates. anvil_state.json stores
    // a one-byte code "0x00" there (the Playground bundle has it empty), which makes the
    // original test fail with CreateCollision; clearing it restores the fork-block state.
    address constant FAKE_USDC_SPLIT_PAIR = 0xd494a8a743A0a2aF1249c496E457219C15925198;

    ISplitView constant split = ISplitView(SPLIT);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 32_021_100 - 1);
        vm.etch(FAKE_USDC_SPLIT_PAIR, "");
        vm.label(SPLIT, "Split");
        vm.label(address(KUB_SPLIT), "KUB_Split");
        vm.label(address(BUSDT_SPLIT), "BUSDT_Split");
    }

    function _applyPatch() internal {
        vm.etch(SPLIT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (KubSplitExploit exploit) {
        exploit = new KubSplitExploit();
        deal(address(FAKE_USDC), address(exploit), 10_000e18);
    }

    function _runAttack(KubSplitExploit exploit) internal {
        // tx.origin must be the exploiter EOA (the attacker's fakeUSDC checks it).
        vm.prank(EXPLOITER, EXPLOITER);
        exploit.attack();
    }

    /// Control: on the original Split the attack nets ~22,049 BUSDT and ~126 KUB.
    function test_vulnerable_exploitProfits() public {
        uint256 poolBusdtBefore = BUSDT.balanceOf(address(BUSDT_SPLIT));
        uint256 splitsBefore = split.allSp();
        KubSplitExploit exploit = _deployExploit();
        _runAttack(exploit);
        emit log_named_decimal_uint("vulnerable: attacker BUSDT", BUSDT.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("vulnerable: attacker KUB", KUB.balanceOf(address(exploit)), 18);
        emit log_named_uint("vulnerable: splits applied", split.allSp() - splitsBefore);
        emit log_named_decimal_uint("vulnerable: BUSDT/Split pool BUSDT before", poolBusdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: BUSDT/Split pool BUSDT after", BUSDT.balanceOf(address(BUSDT_SPLIT)), 18);
        assertGt(BUSDT.balanceOf(address(exploit)), 20_000e18, "the original Split is drained");
    }

    /// The same attack against the patched Split: the price pool is pushed over the threshold
    /// exactly as before, but only one split happens, so the 30 zero-value transfers double
    /// nothing, the skims return nothing, and the attacker cannot fund the fakeUSDC/Split pair.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBusdtBefore = BUSDT.balanceOf(address(BUSDT_SPLIT));
        uint256 poolKubBefore = KUB.balanceOf(address(KUB_SPLIT));
        uint256 supplyBefore = split.totalSupply();
        uint256 splitsBefore = split.allSp();
        KubSplitExploit exploit = _deployExploit();
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        _runAttack(exploit);
        emit log_named_decimal_uint("patched: attacker BUSDT", BUSDT.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: BUSDT/Split pool BUSDT", BUSDT.balanceOf(address(BUSDT_SPLIT)), 18);
        emit log_named_decimal_uint("patched: KUB/Split pool KUB", KUB.balanceOf(address(KUB_SPLIT)), 18);
        assertEq(BUSDT.balanceOf(address(exploit)), 0, "no BUSDT profit");
        assertEq(KUB.balanceOf(address(exploit)), 0, "no KUB profit");
        assertEq(BUSDT.balanceOf(address(BUSDT_SPLIT)), poolBusdtBefore, "BUSDT/Split pool keeps its BUSDT");
        assertEq(KUB.balanceOf(address(KUB_SPLIT)), poolKubBefore, "KUB/Split pool keeps its KUB");
        assertEq(split.totalSupply(), supplyBefore, "Split supply unchanged");
        assertEq(split.allSp(), splitsBefore, "no split recorded");
    }

    /// An honest buyer and a price rise in the KUB/Split pool, then two ordinary transfers.
    /// Returns the split count and supply after each transfer.
    function _priceRiseThenTwoTransfers()
        internal
        returns (uint256 sp0, uint256 sp1, uint256 sp2, uint256 supply0, uint256 supply1, uint256 supply2)
    {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        // alice buys Split with 1,000 BUSDT on the BUSDT/Split pool.
        deal(address(BUSDT), alice, 1_000e18);
        address[] memory path = new address[](2);
        path[0] = address(BUSDT);
        path[1] = SPLIT;
        vm.startPrank(alice);
        BUSDT.approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(1_000e18, 0, path, alice, block.timestamp);
        vm.stopPrank();
        uint256 bought = split.balanceOf(alice);
        assertGt(bought, 0, "alice bought Split");

        // The KUB value of the price pool rises (10 KUB more, synced): getTokenPrice() > 100 USDT.
        deal(address(KUB), address(this), 10e18);
        KUB.transfer(address(KUB_SPLIT), 10e18);
        KUB_SPLIT.sync();
        (, uint112 poolSplitBefore,) = KUB_SPLIT.getReserves();

        sp0 = split.allSp();
        supply0 = split.totalSupply();

        vm.prank(alice);
        split.transfer(bob, 1e18); // first transfer after the rise: triggers a split
        sp1 = split.allSp();
        supply1 = split.totalSupply();
        assertEq(split.balanceOf(bob), 1e18, "bob receives the amount sent");

        vm.prank(alice);
        split.transfer(bob, 1e18); // second transfer
        sp2 = split.allSp();
        supply2 = split.totalSupply();

        (, uint112 poolSplitAfter,) = KUB_SPLIT.getReserves();
        emit log_named_decimal_uint("alice bought Split", bought, 18);
        emit log_named_decimal_uint("KUB/Split pool Split reserve before", poolSplitBefore, 18);
        emit log_named_decimal_uint("KUB/Split pool Split reserve after", poolSplitAfter, 18);
        emit log_named_uint("splits: before / after 1st / after 2nd transfer", sp0 * 1e6 + sp1 * 1e3 + sp2);
    }

    /// The token still works and its split still works, once: the first transfer after the
    /// price rise doubles supply, balances and the price pool's reserve; the second does not.
    function test_patched_splitHappensOnceAndTransfersWork() public {
        _applyPatch();
        (uint256 sp0, uint256 sp1, uint256 sp2, uint256 supply0, uint256 supply1, uint256 supply2) =
            _priceRiseThenTwoTransfers();
        assertEq(sp1, sp0 + 1, "one split on the first transfer");
        assertEq(supply1, supply0 * 2, "supply doubled once");
        assertEq(sp2, sp1, "no second split: the pool's price halved");
        assertEq(supply2, supply1, "supply unchanged by the second transfer");
        (, uint112 poolSplit,) = KUB_SPLIT.getReserves();
        assertEq(uint256(poolSplit), split.balanceOf(address(KUB_SPLIT)), "price pool synced to its doubled balance");
    }

    /// Control for the test above: on the original code every transfer splits again.
    function test_vulnerable_splitRepeatsOnEveryTransfer() public {
        (uint256 sp0, uint256 sp1, uint256 sp2,, uint256 supply1, uint256 supply2) = _priceRiseThenTwoTransfers();
        assertEq(sp1, sp0 + 1, "one split on the first transfer");
        assertEq(sp2, sp1 + 1, "and another on the second");
        assertEq(supply2, supply1 * 2, "supply doubled again");
    }
}
