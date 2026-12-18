// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

// The PoC's own attack contract (MovieAttacker) and interfaces, reused unchanged.
import "./MovieToken_exp.sol";

// Patch verification for the Movie Token (MT) incident (BSC, March 2026).
//
// The fix (patch/fix.diff): on a taxed sell, MT._transfer no longer adds the net amount it
// sends to the pair to `pendingBurnAmount`. The sold tokens are counted once (as pair
// inventory), so the public daily pool extraction has nothing extra to burn out of the pair.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/core/MT.sol) compiled with the on-chain contract's exact compiler
// settings (0.8.20, viaIR), immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-03-MovieToken_exp --match-path test/MovieToken_patch.sol -vv

interface IMT {
    function pendingBurnAmount() external view returns (uint256);
    function deflationStopped() external view returns (bool);
    function accumulatedToPool() external view returns (uint256);
    function accumulatedToEco() external view returns (uint256);
    function feeProcessingThreshold() external view returns (uint256);
    function lastPoolExtractionTime() external view returns (uint256);
}

address constant P_MT = 0xb32979f3A5b426a4A6Ae920f2B391D885Abf4C18;
address constant P_WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
address constant P_PAIR = 0x037E6EB26275DBfE3A5244239BBe973f1A56b449;
address constant P_ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
address constant P_LP_MINING = 0x139bd2ECFDE76f5311D7beeb2E05cba6feDE26D6;
address constant P_MOOLAH = 0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C;
address constant P_DEAD = 0x000000000000000000000000000000000000dEaD;

/// The PoC's attack steps 1-7 (copied from MovieAttacker._core), run on pre-funded WBNB
/// instead of the Moolah flash. Step 8 (the final dump) is replaced by a quote, so the
/// test can measure whether selling everything could ever repay the capital.
contract MovieAttackerProbe {
    uint256 constant TINY_MT = 0.2 ether;
    uint256 constant BIG_MT = 10_000_000 ether;

    function pancakeCall(address, uint256, uint256, bytes calldata) external {
        require(msg.sender == P_PAIR, "only pair");
        IERC20(P_MT).transfer(P_PAIR, IERC20(P_MT).balanceOf(address(this)));
    }

    receive() external payable {}

    /// Returns the MT left before the dump and the best-case WBNB it could fetch.
    function runUntilDump() external returns (uint256 mtLeft, uint256 bestCaseWbnb) {
        IERC20(P_WBNB).approve(P_ROUTER, type(uint256).max);
        IERC20(P_MT).approve(P_ROUTER, type(uint256).max);

        address[] memory path = new address[](2);
        path[0] = P_WBNB;
        path[1] = P_MT;
        uint256[] memory amtsIn = IPancakeRouter(P_ROUTER).getAmountsIn(TINY_MT, path);
        IERC20(P_WBNB).transfer(P_PAIR, amtsIn[0]);
        IPancakePair(P_PAIR).swap(TINY_MT, 0, address(this), "");

        IERC20(P_MT).transfer(P_PAIR, IERC20(P_MT).balanceOf(address(this)));
        IERC20(P_WBNB).transfer(P_PAIR, amtsIn[0]);
        IPancakePair(P_PAIR).mint(address(this));

        _buyToRouter(BIG_MT);

        uint256 lpBal = IPancakePair(P_PAIR).balanceOf(address(this));
        IPancakePair(P_PAIR).approve(P_ROUTER, type(uint256).max);
        IPancakeRouter(P_ROUTER).removeLiquidityETHSupportingFeeOnTransferTokens(
            P_MT, lpBal / 2, 0, 0, address(this), block.timestamp + 1
        );

        IPancakePair(P_PAIR).swap(0, 397_326_111_698_973_246_236, address(this), hex"01");

        _buyToRouter(BIG_MT);
        lpBal = IPancakePair(P_PAIR).balanceOf(address(this));
        if (lpBal > 0) {
            IPancakeRouter(P_ROUTER).removeLiquidityETHSupportingFeeOnTransferTokens(
                P_MT, lpBal, 0, 0, address(this), block.timestamp + 1
            );
        }

        ILPMining(P_LP_MINING).distributeDailyRewards();

        mtLeft = IERC20(P_MT).balanceOf(address(this));
        // Best case for the attacker: the whole 90% net (10% sell tax) reaches the pair at the
        // current reserves (ignores the fee processing that sells MT into the pair first).
        address[] memory sellPath = new address[](2);
        sellPath[0] = P_MT;
        sellPath[1] = P_WBNB;
        bestCaseWbnb = IPancakeRouter(P_ROUTER).getAmountsOut(mtLeft * 9 / 10, sellPath)[1];
    }

    function _buyToRouter(uint256 mtOutDesired) internal {
        address[] memory path = new address[](2);
        path[0] = P_WBNB;
        path[1] = P_MT;
        uint256 wbnbIn = IPancakeRouter(P_ROUTER).getAmountsIn(mtOutDesired, path)[0];
        uint256 have = IERC20(P_WBNB).balanceOf(address(this));
        if (wbnbIn > have * 95 / 100) wbnbIn = have * 95 / 100;
        IPancakeRouter(P_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            wbnbIn, 0, path, P_ROUTER, block.timestamp
        );
    }
}

contract MovieTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb32979f3a5b426a4a6ae920f2b391d885abf4c18.hex";
    uint256 constant FORK_BLOCK = 85_677_690;

    IMT constant mt = IMT(P_MT);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(P_MT, "MT");
        vm.label(P_PAIR, "MT/WBNB pair");
        vm.label(P_LP_MINING, "LP_MINING");
        vm.label(P_MOOLAH, "MOOLAH");
    }

    function _applyPatch() internal {
        vm.etch(P_MT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original MT the PoC drains the pair's WBNB.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairWbnbBefore = IERC20(P_WBNB).balanceOf(P_PAIR);
        MovieAttacker attacker = new MovieAttacker();
        attacker.attack();
        uint256 profit = IERC20(P_WBNB).balanceOf(address(this));
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB before", pairWbnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB after", IERC20(P_WBNB).balanceOf(P_PAIR), 18);
        assertGt(profit, 300 ether, "vulnerable MT should be exploitable");
    }

    /// The patched MT: the same attack (same contract, same calls, same Moolah flash) reverts
    /// and nothing leaves the pair or the flash lender.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(mt.pendingBurnAmount(), 0, "no pending burn at the fork block");
        uint256 pairWbnbBefore = IERC20(P_WBNB).balanceOf(P_PAIR);
        uint256 pairMtBefore = IERC20(P_MT).balanceOf(P_PAIR);
        uint256 moolahBefore = IERC20(P_WBNB).balanceOf(P_MOOLAH);
        uint256 deadBefore = IERC20(P_MT).balanceOf(P_DEAD);

        MovieAttacker attacker = new MovieAttacker();
        vm.expectRevert(bytes("PancakeLibrary: INSUFFICIENT_INPUT_AMOUNT"));
        attacker.attack();

        emit log_named_decimal_uint("patched: pair WBNB kept", IERC20(P_WBNB).balanceOf(P_PAIR), 18);
        emit log_named_decimal_uint("patched: pair MT kept", IERC20(P_MT).balanceOf(P_PAIR), 18);
        assertEq(IERC20(P_WBNB).balanceOf(P_PAIR), pairWbnbBefore, "pair WBNB not drained");
        assertEq(IERC20(P_MT).balanceOf(P_PAIR), pairMtBefore, "pair MT not burned");
        assertEq(IERC20(P_WBNB).balanceOf(P_MOOLAH), moolahBefore, "flash lender untouched");
        assertEq(IERC20(P_MT).balanceOf(P_DEAD), deadBefore, "nothing burned");
        assertEq(IERC20(P_WBNB).balanceOf(address(this)), 0, "no profit");
    }

    /// Why the attack fails on the patched MT, independent of how the final sell reverts:
    /// after steps 1-7 the flash repayment recorded no pending burn, the pool keeps its MT,
    /// and even a best-case sale of all remaining MT cannot buy back the WBNB spent.
    function test_patched_attackCannotRecoverCapital() public {
        _applyPatch();
        uint256 capital = IERC20(P_WBNB).balanceOf(P_MOOLAH); // what the Moolah flash lends
        MovieAttackerProbe probe = new MovieAttackerProbe();
        deal(P_WBNB, address(probe), capital);
        uint256 pairMtBefore = IERC20(P_MT).balanceOf(P_PAIR);

        (uint256 mtLeft, uint256 bestCase) = probe.runUntilDump();
        uint256 wbnbLeft = IERC20(P_WBNB).balanceOf(address(probe));

        emit log_named_decimal_uint("patched: pendingBurnAmount after the flash repayment", mt.pendingBurnAmount(), 18);
        emit log_named_decimal_uint("patched: pair MT before", pairMtBefore, 18);
        emit log_named_decimal_uint("patched: pair MT after daily extraction", IERC20(P_MT).balanceOf(P_PAIR), 18);
        emit log_named_decimal_uint("patched: attacker MT before the dump", mtLeft, 18);
        emit log_named_decimal_uint("patched: WBNB spent so far", capital - wbnbLeft, 18);
        emit log_named_decimal_uint("patched: best-case WBNB from selling all MT", bestCase, 18);
        assertEq(mt.pendingBurnAmount(), 0, "sells record no pending burn");
        assertFalse(mt.deflationStopped(), "pool was not hollowed out");
        assertLt(wbnbLeft + bestCase, capital, "the attack cannot repay its capital");
    }

    /// The patched MT still runs its tokenomics: an honest sell pays the 10% tax and delivers
    /// 90% to the pair, and the public daily extraction still moves 1% of the pool to LP mining.
    function test_patched_honestSellAndDailyExtractionStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1000 ether;
        deal(P_MT, alice, amount);
        // Keep the sale below the fee-processing threshold so it is a plain taxed sell.
        assertLt(mt.accumulatedToPool() + mt.accumulatedToEco() + amount / 10, mt.feeProcessingThreshold());

        uint256 pairMtBefore = IERC20(P_MT).balanceOf(P_PAIR);
        uint256 mtContractBefore = IERC20(P_MT).balanceOf(P_MT);
        address[] memory path = new address[](2);
        path[0] = P_MT;
        path[1] = P_WBNB;
        vm.startPrank(alice);
        IERC20(P_MT).approve(P_ROUTER, amount);
        IPancakeRouter(P_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            amount, 0, path, alice, block.timestamp
        );
        vm.stopPrank();

        assertEq(IERC20(P_MT).balanceOf(alice), 0, "alice sold everything");
        assertEq(IERC20(P_MT).balanceOf(P_PAIR) - pairMtBefore, amount * 9 / 10, "pair receives the 90% net");
        assertEq(IERC20(P_MT).balanceOf(P_MT) - mtContractBefore, amount / 10, "10% tax kept by MT");
        assertEq(mt.pendingBurnAmount(), 0, "the sale is not counted a second time");
        uint256 wbnbOut = IERC20(P_WBNB).balanceOf(alice);
        assertGt(wbnbOut, 0, "alice received WBNB");
        emit log_named_decimal_uint("patched: alice sold 1000 MT for WBNB", wbnbOut, 18);

        // Daily extraction (permissionless) still runs: about 1% of the pair's MT goes to LP mining.
        uint256 pairMtMid = IERC20(P_MT).balanceOf(P_PAIR);
        uint256 lpMiningBefore = IERC20(P_MT).balanceOf(P_LP_MINING);
        uint256 deadBefore = IERC20(P_MT).balanceOf(P_DEAD);
        ILPMining(P_LP_MINING).distributeDailyRewards();
        uint256 extracted = pairMtMid - IERC20(P_MT).balanceOf(P_PAIR);
        emit log_named_decimal_uint("patched: daily extraction from the pair", extracted, 18);
        assertGt(extracted, 0, "daily extraction runs");
        assertLe(extracted, pairMtMid / 100, "about 1% of the pool, nothing more");
        assertGt(IERC20(P_MT).balanceOf(P_LP_MINING) + IERC20(P_MT).balanceOf(P_DEAD), lpMiningBefore + deadBefore);
        (uint112 r0,,) = IPancakePair(P_PAIR).getReserves();
        assertEq(uint256(r0), IERC20(P_MT).balanceOf(P_PAIR), "pair synced");
    }
}
