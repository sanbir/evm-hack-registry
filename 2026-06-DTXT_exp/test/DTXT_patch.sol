// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    DTXTSeedHelper,
    DTXTExploit,
    ATTACKER,
    HISTORICAL_DTXT_HELPER,
    DTXT_TOKEN,
    DTXT_USDT_PAIR,
    PANCAKE_ROUTER,
    USDT_TOKEN
} from "./DTXT_exp.sol";

// Patch verification for the DTXT (BSC, June 2026) add-liquidity misclassification.
//
// The fix (patch/fix.diff): DTXT._transfer() no longer forwards a transfer INTO the pair
// fee-free when _isLiquidity() reports an "add". That report only means "the pair's USDT
// balance is above its reserve", which a 1-wei USDT donation fakes. Every transfer into the
// pair by a non-excluded holder now takes the sell path: the trading-start check
// (`require(block.timestamp >= startSwapTime, "not start")`) and the 5% sell fee. For an
// add-shaped transfer it only skips the internal fee swap (swapFee/swapDelFee), as the original
// early return did, so that swap cannot absorb an honest adder's USDT already in the pair.
// The patched runtime in patch/runtime/<address>.hex is patch/src/DTXT.sol compiled with the
// on-chain compiler settings (0.8.18, optimizer 200, london) by crypto-training's
// scripts/build-poc-patch.mjs; it reproduces the deployed bytecode when built from the
// unmodified source.
//
// anvil_state.json only holds the storage slots the original attack touched. The sell path
// that the fix routes the attack into reads DTXT slots the original path never read, which
// therefore come back as 0 from the local state. _restoreOnChainState() writes them back with
// DTXT's real values (read from BSC). Those cannot have changed since deployment: there is no
// setter for the router, distributor, USDT, wallet addresses or fees, and startSwapTime is only
// ever written by startTrade(), which sets a finite timestamp; it is still type(uint256).max on
// BSC today, so trading was never opened. _owner (only used here to call startTrade() in the
// functionality tests) is set to its current value, receiveAddress. The same values (read with
// `cast storage` at block 102432239) are the overlay's storageOverrides in patch/patch.json.
//
// Run offline: _shared/run_poc.sh 2026-06-DTXT_exp --match-path test/DTXT_patch.sol -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IPairP {
    function getReserves() external view returns (uint112, uint112, uint32);
    function balanceOf(address) external view returns (uint256);
}

interface IRouterP {
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256, uint256, uint256);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IDTXTP {
    function startTrade() external;
    function startSwapTime() external view returns (uint256);
    function owner() external view returns (address);
    function excludeFromFees(address account, bool excluded) external;
}

contract DTXTPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xac9bf7c320d4ce2d0ac978b83955dd67351897d2.hex";
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    address constant USDT_DISTRIBUTOR = 0xcf7288FBFaB2eF7ec55939BdaE8CDA8D4673c8F1; // DTXT._usdtDistributor
    address constant MARKET_ADDRESS = 0x4c7EaaC3E40e2E831c336B7b86591aFFbcfe18af; // DTXT.marketAddress

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 102_432_239);
        _restoreOnChainState();
        vm.label(DTXT_TOKEN, "DTXT");
        vm.label(DTXT_USDT_PAIR, "DTXT/USDT pair");
        vm.label(USDT_TOKEN, "USDT");
    }

    /// DTXT storage slots missing from anvil_state.json, set to their on-chain values.
    function _restoreOnChainState() internal {
        _store(5, uint256(uint160(0x1AFb9CD532010efB919661cAd1597B57d3E69b6f))); // _owner
        _store(6, uint256(uint160(0x10ED43C718714eb63d5aA57B78B54704E256024E))); // uniswapV2Router
        _store(8, uint256(uint160(0xcf7288FBFaB2eF7ec55939BdaE8CDA8D4673c8F1))); // _usdtDistributor
        _store(9, type(uint256).max); // startSwapTime: trading never started
        _store(10, uint256(uint160(0x1AFb9CD532010efB919661cAd1597B57d3E69b6f))); // receiveAddress
        _store(11, uint256(uint160(0x4c7EaaC3E40e2E831c336B7b86591aFFbcfe18af))); // marketAddress
        _store(12, uint256(uint160(0xecF9A767814A036239600EB2a76b2315351EcE96))); // liqudityLpReciever
        _store(15, 20); // buyDesFee
        _store(16, 10); // buyEnvFee
        _store(17, 40); // sellDesFee
        _store(18, 10); // sellEnvFee
        _store(20, 485); // addPersent
        _store(24, uint256(uint160(USDT_TOKEN))); // USDT
    }

    function _store(uint256 slot, uint256 value) internal {
        vm.store(DTXT_TOKEN, bytes32(slot), bytes32(value));
    }

    function _applyPatch() internal {
        vm.etch(DTXT_TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/DTXT_exp.sol (ContractTest.testExploit), using its own contracts.
    /// Deployed with CREATE2: anvil_state.json already has code at this test contract's first
    /// CREATE address (the reason testExploit() itself now fails with CreateCollision).
    function _deployAttack() internal returns (DTXTExploit exploit) {
        DTXTSeedHelper helper = new DTXTSeedHelper{salt: bytes32(uint256(0xd7))}();
        deal(DTXT_TOKEN, address(helper), IERC20P(DTXT_TOKEN).balanceOf(HISTORICAL_DTXT_HELPER));
        exploit = new DTXTExploit{salt: bytes32(uint256(0xd7))}(address(helper), ATTACKER);
    }

    function _usdt(address who) internal view returns (uint256) {
        return IERC20P(USDT_TOKEN).balanceOf(who);
    }

    /// Control: the original DTXT (with the restored on-chain state) is drained.
    function test_vulnerable_pairUsdtDrained() public {
        assertEq(IDTXTP(DTXT_TOKEN).startSwapTime(), type(uint256).max, "trading not open");
        DTXTExploit exploit = _deployAttack();
        uint256 attackerBefore = _usdt(ATTACKER);
        uint256 pairBefore = _usdt(DTXT_USDT_PAIR);

        vm.prank(ATTACKER);
        exploit.execute();

        uint256 profit = _usdt(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", _usdt(DTXT_USDT_PAIR), 18);
        assertGt(profit, 35_000 ether, "vulnerable DTXT lets the attacker drain the pair");
    }

    /// The same attack against the patched DTXT reverts: its first DTXT transfer into the pair
    /// (the helper's addLiquidity, USDT sent first so _isLiquidity() reports an "add") is now a
    /// sell, and trading was never opened. DTXT reverts with "not start"; Pancake's router
    /// re-throws it as "TransferHelper: TRANSFER_FROM_FAILED".
    function test_patched_exploitBlocked() public {
        _applyPatch();
        DTXTExploit exploit = _deployAttack();
        uint256 attackerBefore = _usdt(ATTACKER);
        uint256 pairBefore = _usdt(DTXT_USDT_PAIR);
        (uint112 r0Before, uint112 r1Before,) = IPairP(DTXT_USDT_PAIR).getReserves();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("TransferHelper: TRANSFER_FROM_FAILED"));
        exploit.execute();

        (uint112 r0After, uint112 r1After,) = IPairP(DTXT_USDT_PAIR).getReserves();
        emit log_named_decimal_uint("patched: attacker USDT profit", _usdt(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after", _usdt(DTXT_USDT_PAIR), 18);
        assertEq(_usdt(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(_usdt(DTXT_USDT_PAIR), pairBefore, "pair keeps its USDT");
        assertEq(r0After, r0Before, "USDT reserve unchanged");
        assertEq(r1After, r1Before, "DTXT reserve unchanged");
    }

    /// The trick itself on the patched DTXT: a 1-wei USDT donation no longer turns a transfer
    /// into the pair into a fee-free "add". Before launch it reverts; after launch it is taxed.
    function test_patched_donatedSellIsTaxedAfterLaunch() public {
        _applyPatch();
        address seller = makeAddr("seller");
        uint256 amount = 1_000_000 ether;
        deal(DTXT_TOKEN, seller, amount * 2); // _transfer caps a transfer at 99.9999% of the balance
        deal(USDT_TOKEN, seller, 1);

        vm.startPrank(seller);
        IERC20P(USDT_TOKEN).transfer(DTXT_USDT_PAIR, 1); // the 1-wei donation
        vm.expectRevert(bytes("not start"));
        IERC20P(DTXT_TOKEN).transfer(DTXT_USDT_PAIR, amount);
        vm.stopPrank();

        vm.prank(IDTXTP(DTXT_TOKEN).owner());
        IDTXTP(DTXT_TOKEN).startTrade();

        uint256 pairBefore = IERC20P(DTXT_TOKEN).balanceOf(DTXT_USDT_PAIR);
        uint256 deadBefore = IERC20P(DTXT_TOKEN).balanceOf(DEAD);
        uint256 tokenBefore = IERC20P(DTXT_TOKEN).balanceOf(DTXT_TOKEN);
        vm.prank(seller);
        IERC20P(DTXT_TOKEN).transfer(DTXT_USDT_PAIR, amount);
        uint256 received = IERC20P(DTXT_TOKEN).balanceOf(DTXT_USDT_PAIR) - pairBefore;
        emit log_named_decimal_uint("patched: DTXT sent into the pair", amount, 18);
        emit log_named_decimal_uint("patched: DTXT the pair received", received, 18);
        assertEq(received, amount - amount * 40 / 1000 - amount * 10 / 1000, "5% sell fee charged despite the donation");
        assertEq(IERC20P(DTXT_TOKEN).balanceOf(DEAD) - deadBefore, amount * 40 / 1000, "4% burned to 0xdead");
        assertEq(IERC20P(DTXT_TOKEN).balanceOf(DTXT_TOKEN) - tokenBefore, amount * 10 / 1000, "1% dividend to the token");
    }

    /// DTXT state its constructor set that the fee swap reads, missing from anvil_state.json:
    /// the approvals DTXT -> router, DTXT's USDT -> router and the token distributor's USDT ->
    /// DTXT (all type(uint256).max on BSC at block 102432239, `cast call ... allowance`), and
    /// the token contract's own fee exclusion (`isExcludedFromFees(DTXT)` is true there).
    function _restoreConstructorState() internal {
        vm.prank(IDTXTP(DTXT_TOKEN).owner());
        IDTXTP(DTXT_TOKEN).excludeFromFees(DTXT_TOKEN, true);
        vm.prank(DTXT_TOKEN);
        IERC20P(DTXT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        vm.prank(DTXT_TOKEN);
        IERC20P(USDT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        vm.prank(USDT_DISTRIBUTOR);
        IERC20P(USDT_TOKEN).approve(DTXT_TOKEN, type(uint256).max);
    }

    function _sell(address seller, uint256 amount) internal {
        address[] memory path = new address[](2);
        path[0] = DTXT_TOKEN;
        path[1] = USDT_TOKEN;
        deal(DTXT_TOKEN, seller, amount * 2); // _transfer caps a transfer at 99.9999% of the balance
        vm.startPrank(seller);
        IERC20P(DTXT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        IRouterP(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            amount, 0, path, seller, block.timestamp
        );
        vm.stopPrank();
    }

    /// Liquidity still works after launch, with sell fees already pending in the token contract
    /// (swapTokensAtAmount is 0, so any pending fee makes swapFee() swap through the pair).
    /// A router add with USDT as tokenA puts the USDT into the pair before DTXT's transfer runs;
    /// the patched _transfer() skips the fee swap for that add-shaped transfer, so the pair does
    /// not absorb the adder's USDT and LP is minted. The DTXT side pays the 5% sell fee.
    /// A later ordinary sell still swaps the pending fees out.
    function test_patched_addLiquidityAfterLaunch() public {
        _applyPatch();
        _restoreConstructorState();
        vm.prank(IDTXTP(DTXT_TOKEN).owner());
        IDTXTP(DTXT_TOKEN).startTrade();

        // A taxed sell first: its 1% dividend stays in the token contract as a pending fee.
        _sell(makeAddr("seller"), 100_000 ether);
        uint256 pendingFee = IERC20P(DTXT_TOKEN).balanceOf(DTXT_TOKEN);
        emit log_named_decimal_uint("patched: DTXT fee pending in the token before the add", pendingFee, 18);
        assertEq(pendingFee, 100_000 ether * 10 / 1000, "1% sell dividend pending");

        address lp = makeAddr("lp");
        (uint112 r0, uint112 r1,) = IPairP(DTXT_USDT_PAIR).getReserves();
        uint256 usdtIn = 1_000 ether;
        uint256 dtxtIn = usdtIn * r1 / r0;
        deal(USDT_TOKEN, lp, usdtIn);
        deal(DTXT_TOKEN, lp, dtxtIn * 2);

        vm.startPrank(lp);
        IERC20P(USDT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        IERC20P(DTXT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        (uint256 usedUsdt, uint256 usedDtxt, uint256 liquidity) = IRouterP(PANCAKE_ROUTER)
            .addLiquidity(USDT_TOKEN, DTXT_TOKEN, usdtIn, dtxtIn, 0, 0, lp, block.timestamp);
        vm.stopPrank();

        (uint112 r0After, uint112 r1After,) = IPairP(DTXT_USDT_PAIR).getReserves();
        emit log_named_decimal_uint("patched: LP minted (USDT-first add, fees pending)", liquidity, 18);
        assertGt(liquidity, 0, "LP minted");
        assertEq(IPairP(DTXT_USDT_PAIR).balanceOf(lp), liquidity, "LP credited to the provider");
        assertEq(uint256(r0After) - r0, usedUsdt, "USDT reserve grows by the whole deposit");
        assertEq(uint256(r1After) - r1, usedDtxt - usedDtxt * 40 / 1000 - usedDtxt * 10 / 1000, "DTXT reserve grows by the deposit minus the 5% sell fee");
        assertEq(
            IERC20P(DTXT_TOKEN).balanceOf(DTXT_TOKEN),
            pendingFee + usedDtxt * 10 / 1000,
            "no fee swap during the add; its own 1% dividend is added"
        );

        // The next ordinary sell swaps the pending fees to USDT for the market wallet.
        uint256 marketBefore = _usdt(MARKET_ADDRESS);
        _sell(makeAddr("seller2"), 100_000 ether);
        emit log_named_decimal_uint("patched: USDT to the market wallet from the fee swap", _usdt(MARKET_ADDRESS) - marketBefore, 18);
        assertGt(_usdt(MARKET_ADDRESS), marketBefore, "pending fees swapped on the next sell");
        assertEq(IERC20P(DTXT_TOKEN).balanceOf(DTXT_TOKEN), 100_000 ether * 10 / 1000, "only the new sell's dividend remains");
    }
}
