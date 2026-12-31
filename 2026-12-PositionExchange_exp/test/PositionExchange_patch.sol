// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-PositionExchange.sol";

// Patch verification for the Position Exchange order-book double refund (BNB Chain, 2026-12-16).
//
// The fix (patch/fix.diff): LiquidityBitmap.unsetBitsRange, which marks the pips a taker consumed
// whole as filled by clearing their bits, also clears the lowest pip of the range when that pip is
// bit 255 of the previous bitmap word. The PairManager implementation is the contract whose code is
// etched (the proxy 0x18da82E2... delegates to it, so the proxy's storage is untouched).
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// settings (the original source reproduces the deployed bytecode, so the patched runtime differs
// only by the fix); crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-PositionExchange_exp --match-path test/PositionExchange_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IHouse {
    enum Side {
        BUY,
        SELL
    }

    function openLimitOrder(address pairManager, Side side, uint256 quantity, uint128 pip) external payable;
    function cancelLimitOrder(address pairManager, uint64 orderIdx, uint128 pip) external;
    function cancelAllLimitOrder(address pairManager) external;
    function claimAsset(address pairManager) external;
}

interface IPair {
    function hasLiquidity(uint128 pip) external view returns (bool);
    function getCurrentPip() external view returns (uint128);
    function getPendingOrderDetail(uint128 pip, uint64 orderId)
        external
        view
        returns (bool isFilled, bool isBuy, uint256 size, uint256 partialFilled);
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant PAIR_MANAGER = 0x18da82E287Dc9F684E437c55448F2AF9EEED29d7; // proxy; base USDT, quote BUSD
address constant PAIR_MANAGER_IMPL = 0x46B0Dd60f66B4eCE9458AA7088153928EC6D3327; // the etched code
IToken constant USDT = IToken(0x55d398326f99059fF775485246999027B3197955);
IToken constant BUSD = IToken(0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56);
IHouse constant SPOT_HOUSE = IHouse(0xFC7272905E92f00e90cF3DF0b6F95A25230bd86C);

// Word 4,400 of the liquidity bitmap starts at this pip.
uint128 constant BOUNDARY_PIP = 4400 * 256;
uint256 constant BUY_SIZE = 69_383_931_208_805_339_180; // the attack's buy at BOUNDARY_PIP - 1
uint256 constant SMALL_BUY = 0.001 ether; // the attack's buy at BOUNDARY_PIP

/// An ordinary SpotHouse trader. SpotHouse keys orders by msg.sender, so every party is a contract.
contract Trader {
    constructor() {
        USDT.approve(address(SPOT_HOUSE), type(uint256).max);
        BUSD.approve(address(SPOT_HOUSE), type(uint256).max);
    }

    /// The attack's own book preparation (steps 1 and 2 of the exploit, same calls): clear the asks
    /// below pip 100,100, then make `pip` the current price with a 1 wei buy that is cancelled again.
    function parkPrice(uint128 pip) external {
        SPOT_HOUSE.openLimitOrder(PAIR_MANAGER, IHouse.Side.SELL, 1 ether, 100_100);
        uint256 usdt = USDT.balanceOf(address(this));
        SPOT_HOUSE.openLimitOrder(PAIR_MANAGER, IHouse.Side.BUY, 185_092_113_104_240_167, 100_099);
        USDT.transfer(PAIR_MANAGER, USDT.balanceOf(address(this)) - usdt);
        SPOT_HOUSE.cancelLimitOrder(PAIR_MANAGER, 0, 100_100);
        SPOT_HOUSE.openLimitOrder(PAIR_MANAGER, IHouse.Side.BUY, 1, pip);
        SPOT_HOUSE.cancelLimitOrder(PAIR_MANAGER, 1, pip);
    }

    function open(IHouse.Side side, uint256 quantity, uint128 pip) external {
        SPOT_HOUSE.openLimitOrder(PAIR_MANAGER, side, quantity, pip);
    }

    function cancel(uint64 orderIdx, uint128 pip) external {
        SPOT_HOUSE.cancelLimitOrder(PAIR_MANAGER, orderIdx, pip);
    }

    function cancelAll() external {
        SPOT_HOUSE.cancelAllLimitOrder(PAIR_MANAGER);
    }

    function claim() external {
        SPOT_HOUSE.claimAsset(PAIR_MANAGER);
    }
}

contract PositionExchange_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x46b0dd60f66b4ece9458aa7088153928ec6d3327.hex";

    IPair constant pm = IPair(PAIR_MANAGER);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139_771_335);
        vm.label(address(USDT), "USDT");
        vm.label(address(BUSD), "BUSD");
        vm.label(PAIR_MANAGER, "PairManager USDT/BUSD");
        vm.label(PAIR_MANAGER_IMPL, "PairManager implementation");
        vm.label(address(SPOT_HOUSE), "SpotHouse");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(PAIR_MANAGER_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _trader(uint256 usdt, uint256 busd) internal returns (Trader t) {
        t = new Trader();
        deal(address(USDT), address(t), usdt);
        deal(address(BUSD), address(t), busd);
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-PositionExchange.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original PairManager the exploit drains all the BUSD it held.
    function test_vulnerable_exploitDrainsPairManager() public {
        uint256 poolBusd = BUSD.balanceOf(PAIR_MANAGER);
        uint256 attackerBusd = BUSD.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 gain = BUSD.balanceOf(ATTACKER) - attackerBusd;
        emit log_named_decimal_uint("vulnerable: PairManager BUSD before", poolBusd, 18);
        emit log_named_decimal_uint("vulnerable: PairManager BUSD after", BUSD.balanceOf(PAIR_MANAGER), 18);
        emit log_named_decimal_uint("vulnerable: attacker BUSD gain", gain, 18);
        assertEq(poolBusd, 779_791_553_125_880_659_854);
        assertEq(BUSD.balanceOf(PAIR_MANAGER), 23_528_844_825_800, "PairManager drained");
        assertEq(gain, 701_589_139_942_358_330_284, "attacker profit");
    }

    /// Patched PairManager: the same exploit reverts and the PairManager keeps its BUSD.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBusd = BUSD.balanceOf(PAIR_MANAGER);
        uint256 poolUsdt = USDT.balanceOf(PAIR_MANAGER);
        uint256 attackerBusd = BUSD.balanceOf(ATTACKER);

        Exploit exploit = new Exploit();
        // The filled buy is not refunded a second time, so the contract holds 793.78 BUSD when its
        // swap back to USDT asks for 804.14 BUSD: PancakeSwap's transferFrom fails and the flash
        // loan is rolled back.
        vm.expectRevert(bytes("TransferHelper: TRANSFER_FROM_FAILED"));
        exploit.run();

        emit log_named_decimal_uint("patched: PairManager BUSD after", BUSD.balanceOf(PAIR_MANAGER), 18);
        emit log_named_decimal_uint("patched: attacker BUSD gain", BUSD.balanceOf(ATTACKER) - attackerBusd, 18);
        assertEq(BUSD.balanceOf(PAIR_MANAGER), poolBusd, "PairManager keeps its BUSD");
        assertEq(USDT.balanceOf(PAIR_MANAGER), poolUsdt, "PairManager keeps its USDT");
        assertEq(BUSD.balanceOf(ATTACKER), attackerBusd, "attacker gains nothing");
        assertEq(BUSD.balanceOf(address(exploit)), 0, "nothing left on the exploit contract");
    }

    // ------------------------------------------------------------------
    // The same order sequence without the flash loan, so nothing reverts
    // ------------------------------------------------------------------

    /// The attack's orders with dealt capital instead of a flash loan (nothing has to be repaid, so
    /// the run completes): the buy below the boundary reads as filled and cancelAllLimitOrder pays
    /// no BUSD for it.
    function test_patched_filledBuyIsNotRefunded() public {
        _applyPatch();
        uint256 poolBusdStart = BUSD.balanceOf(PAIR_MANAGER);
        Trader t = _trader(400 ether, 800 ether);

        t.parkPrice(BOUNDARY_PIP + 1);
        t.open(IHouse.Side.BUY, BUY_SIZE, BOUNDARY_PIP - 1);
        t.open(IHouse.Side.BUY, SMALL_BUY, BOUNDARY_PIP);
        t.open(IHouse.Side.SELL, BUY_SIZE + 2 * SMALL_BUY, BOUNDARY_PIP - 2);

        // Both swept pips are cleared, so both buys read as filled.
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP), "pip at the boundary cleared");
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP - 1), "pip below the boundary cleared");
        (bool isFilled,, uint256 size,) = pm.getPendingOrderDetail(BOUNDARY_PIP - 1, 1);
        assertTrue(isFilled, "the taken buy reads as filled");
        assertEq(size, BUY_SIZE);

        uint256 poolBusd = BUSD.balanceOf(PAIR_MANAGER);
        uint256 traderBusd = BUSD.balanceOf(address(t));
        uint256 traderUsdt = USDT.balanceOf(address(t));
        t.cancelAll();

        emit log_named_decimal_uint("patched: PairManager BUSD at the start", poolBusdStart, 18);
        emit log_named_decimal_uint("patched: PairManager BUSD after cancelAllLimitOrder", BUSD.balanceOf(PAIR_MANAGER), 18);
        emit log_named_decimal_uint("patched: BUSD paid by cancelAllLimitOrder", BUSD.balanceOf(address(t)) - traderBusd, 18);
        emit log_named_decimal_uint("patched: USDT paid by cancelAllLimitOrder", USDT.balanceOf(address(t)) - traderUsdt, 18);
        assertEq(BUSD.balanceOf(address(t)), traderBusd, "no BUSD refunded for the filled buy");
        assertEq(BUSD.balanceOf(PAIR_MANAGER), poolBusd, "cancelAllLimitOrder takes no BUSD out");
        assertGe(BUSD.balanceOf(PAIR_MANAGER), poolBusdStart, "the other traders' BUSD is still there");
        // What it does pay: the USDT the two filled buys bought, less the 0.2% fee, plus the 0.001 USDT
        // of the sell that was left resting.
        assertApproxEqAbs(USDT.balanceOf(address(t)) - traderUsdt, (BUY_SIZE + SMALL_BUY) * 998 / 1000 + SMALL_BUY, 1, "filled buys pay out their USDT once");
    }

    // ------------------------------------------------------------------
    // Honest users
    // ------------------------------------------------------------------

    /// A maker and a taker trade across the word boundary: the taker is paid, the maker claims the
    /// USDT it bought, and a buy the taker never reached stays resting and can be cancelled for its
    /// exact BUSD.
    function test_patched_makerAndTakerSettleAcrossBoundary() public {
        _applyPatch();
        Trader arranger = _trader(400 ether, 10 ether);
        arranger.parkPrice(BOUNDARY_PIP + 1);

        Trader maker = _trader(0, 400 ether);
        Trader taker = _trader(20 ether, 0);
        maker.open(IHouse.Side.BUY, 10 ether, BOUNDARY_PIP - 1); // 112.6399 BUSD
        maker.open(IHouse.Side.BUY, 5 ether, BOUNDARY_PIP); // 56.32 BUSD
        maker.open(IHouse.Side.BUY, 2 ether, BOUNDARY_PIP - 3); // 22.52794 BUSD, below the taker's limit
        assertEq(BUSD.balanceOf(address(maker)), 400 ether - 112.6399 ether - 56.32 ether - 22.52794 ether);

        // The taker sells 15 USDT down to BOUNDARY_PIP - 2: it takes the first two buys whole.
        taker.open(IHouse.Side.SELL, 15 ether, BOUNDARY_PIP - 2);
        uint256 takerBusd = BUSD.balanceOf(address(taker));
        emit log_named_decimal_uint("patched: taker BUSD received", takerBusd, 18);
        assertApproxEqAbs(takerBusd, (112.6399 ether + 56.32 ether) * 998 / 1000, 1e10, "taker is paid both buys less the 0.2% fee");
        assertEq(USDT.balanceOf(address(taker)), 5 ether);

        assertFalse(pm.hasLiquidity(BOUNDARY_PIP), "swept pip cleared");
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP - 1), "swept pip below the boundary cleared");
        assertTrue(pm.hasLiquidity(BOUNDARY_PIP - 3), "the buy the taker never reached is still resting");

        // The maker claims what its filled buys bought.
        maker.claim();
        emit log_named_decimal_uint("patched: maker USDT claimed", USDT.balanceOf(address(maker)), 18);
        assertApproxEqAbs(USDT.balanceOf(address(maker)), 15 ether * 998 / 1000, 1, "maker gets the 15 USDT it bought less the 0.2% fee");

        // Its untouched buy is still pending and cancels for exactly what was deposited.
        uint256 makerBusd = BUSD.balanceOf(address(maker));
        maker.cancel(0, BOUNDARY_PIP - 3);
        assertEq(BUSD.balanceOf(address(maker)) - makerBusd, 22.52794 ether, "resting buy refunded once, in full");
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP - 3));
    }

    // A sweep whose lowest pip is the last bit of a word and that spans more than one word: buys in
    // words 4,401, 4,400 and at the last pip of word 4,399, taken by one sell. The same range start
    // sends the original unsetBitsRange into its multi-word branch, where `fromBitPos--` underflows,
    // so on the original code this honest sell cannot execute at all.

    /// Control: on the original code the taker's sell reverts with an arithmetic panic.
    function test_vulnerable_sweepOverTwoBoundariesReverts() public {
        Trader arranger = _trader(400 ether, 10 ether);
        arranger.parkPrice(BOUNDARY_PIP + 259);
        Trader maker = _trader(0, 400 ether);
        Trader taker = _trader(20 ether, 0);
        maker.open(IHouse.Side.BUY, 3 ether, BOUNDARY_PIP + 258);
        maker.open(IHouse.Side.BUY, 5 ether, BOUNDARY_PIP + 5);
        maker.open(IHouse.Side.BUY, 7 ether, BOUNDARY_PIP - 1);
        vm.expectRevert(stdError.arithmeticError);
        taker.open(IHouse.Side.SELL, 15 ether, BOUNDARY_PIP - 2);
    }

    /// Patched: the same sell executes, all three pips are cleared and the maker claims its USDT.
    function test_patched_sweepOverTwoBoundariesSettles() public {
        _applyPatch();
        Trader arranger = _trader(400 ether, 10 ether);
        arranger.parkPrice(BOUNDARY_PIP + 259);
        Trader maker = _trader(0, 400 ether);
        Trader taker = _trader(20 ether, 0);
        maker.open(IHouse.Side.BUY, 3 ether, BOUNDARY_PIP + 258); // word 4,401
        maker.open(IHouse.Side.BUY, 5 ether, BOUNDARY_PIP + 5); // word 4,400
        maker.open(IHouse.Side.BUY, 7 ether, BOUNDARY_PIP - 1); // last pip of word 4,399
        taker.open(IHouse.Side.SELL, 15 ether, BOUNDARY_PIP - 2);

        assertFalse(pm.hasLiquidity(BOUNDARY_PIP + 258));
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP + 5));
        assertFalse(pm.hasLiquidity(BOUNDARY_PIP - 1));
        emit log_named_decimal_uint("patched: taker BUSD received (3 pips, 3 words)", BUSD.balanceOf(address(taker)), 18);
        maker.claim();
        assertApproxEqAbs(USDT.balanceOf(address(maker)), 15 ether * 998 / 1000, 1, "maker gets the 15 USDT it bought less the 0.2% fee");
    }
}
