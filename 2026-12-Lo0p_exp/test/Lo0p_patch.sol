// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-Lo0p.sol";

// Patch verification for the lo0p (LendingHookV2) spot-priced collateral drain (Ethereum, 2026-12-15).
//
// The fix (patch/fix.diff): borrow() no longer values LOOP collateral at the instant getSlot0
// spot. The hook keeps a lagging reference tick that follows the pool tick by at most 10 ticks
// (~0.1 % of price) per block; it is advanced before every public swap with the pre-swap tick,
// and in borrow(). Collateral is valued at the lower of the spot and that reference, so a spot
// pumped a few blocks ago sizes the loan off the price that was in force before the pump.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain hook's exact
// settings (the original source reproduces the deployed bytecode, so the patched runtime differs
// only by the fix; its three immutables are carried over). crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode. vm.etch replaces only the code, so the hook's storage (bands, positions, the
// pool key) is preserved; the two new variables live in a slot the original code never used.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-Lo0p_exp --match-path test/Lo0p_patch.sol -vv

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant HOOK = 0xB0cc755B03aBf0b981Dd57A0FB12b8a54E08facc;
address constant PM = 0x000000000004444c5dc75cB358380D2e3dE08A90;
address constant LOOP_TOKEN = 0x00000000000050806673B532D7486ac114c1De3F;
address constant FUNDER = 0x03a71884aF49450F44598cC380E99e27df310f8F;
address constant VDEBT_WETH = 0xeA51d7853EEFb32b6ee06b1C12E6dcCA88Be0fFE;

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IHook {
    struct Position {
        uint256 collateralLOOP;
        uint256 debtETH;
        uint64 openedAtBlock;
    }

    function borrow(uint256 collateralLOOP) external returns (uint256 boundBand, uint256 debtETH);
    function repay(uint256 boundBand) external payable;
    function quoteBorrow(uint256 collateralLOOP)
        external
        view
        returns (uint256 boundBand, uint256 debtETH, uint256 netToUser, bool feasible);
    function getPosition(address user, uint256 boundBand) external view returns (Position memory);
    function currentSqrtPriceX96() external view returns (uint160);
    function totalOutstandingDebt() external view returns (uint256);
    function totalCollateralLocked() external view returns (uint256);
    function lastSwapBlock() external view returns (uint64);
    // added by the patch
    function refTick() external view returns (int24);
    function refBlock() external view returns (uint64);
}

interface IManager {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct SwapParams {
        bool zeroForOne;
        int256 amountSpecified;
        uint160 sqrtPriceLimitX96;
    }

    function unlock(bytes calldata data) external returns (bytes memory);
    function swap(PoolKey memory key, SwapParams memory params, bytes calldata hookData) external returns (int256);
    function settle() external payable returns (uint256);
    function sync(address currency) external;
    function take(address currency, address to, uint256 amount) external;
}

/// An ordinary user: buys LOOP with an exact-input swap (pays the hook's 1% fee), borrows
/// against it and repays. No cheatcodes.
contract HonestUser {
    function buy(uint256 ethIn) external {
        IManager(PM).unlock(abi.encode(ethIn));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == PM, "only PM");
        uint256 ethIn = abi.decode(data, (uint256));
        int256 packed = IManager(PM).swap(
            IManager.PoolKey({currency0: address(0), currency1: LOOP_TOKEN, fee: 0, tickSpacing: 60, hooks: HOOK}),
            IManager.SwapParams({zeroForOne: true, amountSpecified: -int256(ethIn), sqrtPriceLimitX96: 4_295_128_740}),
            ""
        );
        uint256 ethOwed = uint256(uint128(-int128(packed >> 128)));
        uint256 loopOut = uint256(uint128(int128(packed)));
        IManager(PM).sync(address(0));
        IManager(PM).settle{value: ethOwed}();
        IManager(PM).take(LOOP_TOKEN, address(this), loopOut);
        return "";
    }

    function borrowAll() external returns (uint256 band, uint256 debt, uint256 collateral) {
        collateral = IToken(LOOP_TOKEN).balanceOf(address(this));
        IToken(LOOP_TOKEN).approve(HOOK, collateral);
        (band, debt) = IHook(HOOK).borrow(collateral);
    }

    function repay(uint256 band, uint256 amount) external {
        IHook(HOOK).repay{value: amount}(band);
    }

    receive() external payable {}
}

contract Lo0p_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb0cc755b03abf0b981dd57a0fb12b8a54e08facc.hex";

    uint256 constant FORK_BLOCK = 26_637_448;
    uint256 constant START_CAPITAL = 73 ether; // the Playground seeds the exploit with this
    uint256 constant COLLATERAL = 485_000 ether; // what the exploit posts to borrow()

    IHook constant hook = IHook(HOOK);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(HOOK, "lo0p LendingHookV2");
        vm.label(PM, "Uniswap v4 PoolManager");
        vm.label(LOOP_TOKEN, "LOOP");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(HOOK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The Playground exploit (test/2026-12-Lo0p.sol), deployed and funded as the Playground does.
    function _deployExploit() internal returns (Exploit exploit) {
        vm.prank(ATTACKER);
        exploit = new Exploit();
        vm.deal(address(exploit), START_CAPITAL);
    }

    function _waitPastBuyBlock() internal {
        vm.roll(FORK_BLOCK + 4);
        vm.warp(block.timestamp + 48);
    }

    /// ETH value of `loopAmount` LOOP at a v4 sqrt price (LDF.loopValueInEth).
    function _loopValue(uint160 sqrtP, uint256 loopAmount) internal pure returns (uint256) {
        return ((loopAmount << 96) / sqrtP << 96) / sqrtP;
    }

    // ------------------------------------------------------------------
    // Control: the original hook
    // ------------------------------------------------------------------

    /// On the original code the Playground exploit nets ~22.2 ETH after repaying its loan.
    function test_vulnerable_exploitDrainsPool() public {
        Exploit exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint160 sqrtBeforePump = hook.currentSqrtPriceX96();

        exploit.buy();
        _waitPastBuyBlock();
        (, uint256 quotedDebt,,) = hook.quoteBorrow(COLLATERAL);
        emit log_named_decimal_uint("vulnerable: collateral value before the pump", _loopValue(sqrtBeforePump, COLLATERAL), 18);
        emit log_named_decimal_uint("vulnerable: loan offered against 485,000 LOOP", quotedDebt, 18);

        exploit.finish();
        exploit.repayAave();
        exploit.sweep();

        uint256 gain = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker net ETH", gain, 18);
        // The loan is sized off the pumped spot: more than twice what the whole collateral was
        // worth before the pump (an honest 40% loan would be under half of it).
        assertGt(quotedDebt, 60 ether, "loan sized off the pumped spot");
        assertGt(quotedDebt, 2 * _loopValue(sqrtBeforePump, COLLATERAL), "loan exceeds 2x the pre-pump collateral value");
        assertApproxEqAbs(gain, 22.209_837_269_085_236_411 ether, 0.01 ether, "vulnerable hook should be drained");
        assertLt(IToken(VDEBT_WETH).balanceOf(FUNDER), 0.01 ether, "the 73 ETH loan was repaid");
    }

    // ------------------------------------------------------------------
    // Patched hook
    // ------------------------------------------------------------------

    /// The same exploit against the patched hook: the pump still happens, but the loan is sized
    /// off the pre-pump price, the position is never underwater and finish() reverts. Nothing
    /// is lent, the pool keeps its ETH and the attacker cannot repay the 73 ETH it borrowed.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Exploit exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 pmEthBefore = PM.balance;
        uint256 debtBefore = hook.totalOutstandingDebt();
        uint256 lockedBefore = hook.totalCollateralLocked();
        uint256 aaveDebtBefore = IToken(VDEBT_WETH).balanceOf(FUNDER);

        exploit.buy(); // the fee-free pump is not what the fix changes
        _waitPastBuyBlock();
        (, uint256 quotedDebt,,) = hook.quoteBorrow(COLLATERAL);
        emit log_named_decimal_uint("patched: loan offered against 485,000 LOOP", quotedDebt, 18);

        vm.expectRevert(bytes("not underwater"));
        exploit.finish();

        // The hook lent nothing and holds no new collateral; the pool was not drained.
        assertEq(hook.totalOutstandingDebt(), debtBefore, "no new debt");
        assertEq(hook.totalCollateralLocked(), lockedBefore, "no collateral taken");
        assertGt(PM.balance, pmEthBefore + 70 ether, "pool keeps its ETH plus the attacker's buy-in");

        // The attacker is left holding LOOP and cannot repay the Aave loan.
        vm.expectRevert();
        exploit.repayAave();
        exploit.sweep();
        uint256 swept = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("patched: ETH left to sweep (unspent capital)", swept, 18);
        emit log_named_decimal_uint("patched: pool-manager ETH gained", PM.balance - pmEthBefore, 18);
        assertLt(swept, 2 ether, "only the unspent capital comes back, not a profit");
        assertGe(IToken(VDEBT_WETH).balanceOf(FUNDER), aaveDebtBefore, "the 73 ETH loan is still owed");
        assertEq(IToken(LOOP_TOKEN).balanceOf(address(exploit)), 672_000 ether, "attacker still holds the LOOP it bought");
    }

    /// The mechanism, without the exploit's own `require`: after the same pump and the same wait,
    /// a borrow against the same 485,000 LOOP is sized off the pre-pump price (plus at most
    /// 4 blocks x 10 ticks = 0.4%), not off the pumped spot.
    function test_patched_pumpedSpotDoesNotSizeLoan() public {
        _applyPatch();
        Exploit exploit = _deployExploit();
        uint160 sqrtBeforePump = hook.currentSqrtPriceX96();
        uint256 valueBeforePump = _loopValue(sqrtBeforePump, COLLATERAL);

        exploit.buy();
        _waitPastBuyBlock();
        uint256 valueAtPumpedSpot = _loopValue(hook.currentSqrtPriceX96(), COLLATERAL);

        vm.startPrank(address(exploit));
        IToken(LOOP_TOKEN).approve(HOOK, COLLATERAL);
        (uint256 band, uint256 debt) = hook.borrow(COLLATERAL);
        vm.stopPrank();

        emit log_named_decimal_uint("collateral value before the pump", valueBeforePump, 18);
        emit log_named_decimal_uint("collateral value at the pumped spot", valueAtPumpedSpot, 18);
        emit log_named_decimal_uint("patched: debt lent", debt, 18);
        emit log_named_uint("patched: bound band", band);

        // 40% of the pre-pump value, allowed to drift by 40 ticks (0.4%) and liquidity rounding.
        assertGe(debt, valueBeforePump * 40 / 100 * 99 / 100, "about 40% of the pre-pump value");
        assertLe(debt, valueBeforePump * 40 / 100 * 1005 / 1000, "at most 40% of the pre-pump value + 0.5%");
        // The loan is covered by the collateral at the unmanipulated price ...
        assertLt(debt, valueBeforePump, "loan below the collateral's pre-pump value");
        // ... and is under a fifth of what the pumped spot would have lent (40% of its value).
        assertLt(debt * 5, valueAtPumpedSpot * 40 / 100, "under a fifth of the spot-priced loan");
        assertEq(hook.refBlock(), block.number, "reference synced in borrow");
    }

    /// An honest user: buy 1 ETH of LOOP, let the reference catch up, borrow 40% of the collateral's
    /// spot value, repay in full and get the collateral back.
    function test_patched_honestBorrowAndRepayStillWork() public {
        _applyPatch();
        HonestUser user = new HonestUser();
        vm.deal(address(user), 10 ether);

        user.buy(1 ether);
        uint256 collateral = IToken(LOOP_TOKEN).balanceOf(address(user));
        assertGt(collateral, 0, "bought LOOP");
        assertEq(hook.refBlock(), block.number, "reference synced by the swap");

        // A 1 ETH buy moves the price a few percent; 300 blocks later the reference has caught up
        // with the (unchanged) spot, so the collateral is valued at the spot as before the patch.
        vm.roll(FORK_BLOCK + 300);
        vm.warp(block.timestamp + 3600);
        uint256 valueAtSpot = _loopValue(hook.currentSqrtPriceX96(), collateral);
        (, uint256 quotedDebt,, bool feasible) = hook.quoteBorrow(collateral);
        assertTrue(feasible, "quote feasible");

        uint256 ethBefore = address(user).balance;
        (uint256 band, uint256 debt,) = user.borrowAll();
        emit log_named_decimal_uint("honest: collateral value at spot", valueAtSpot, 18);
        emit log_named_decimal_uint("honest: debt", debt, 18);
        assertApproxEqRel(debt, valueAtSpot * 40 / 100, 0.001e18, "debt is 40% of the spot value");
        assertApproxEqRel(debt, quotedDebt, 0.001e18, "quoteBorrow agrees with borrow");
        assertEq(address(user).balance - ethBefore, debt - debt / 40, "user receives the debt minus the 1% origination fee");
        assertEq(hook.getPosition(address(user), band).collateralLOOP, collateral, "collateral locked");

        // Repay after the 2-block cooldown: the collateral comes back in full.
        vm.roll(block.number + 2);
        user.repay(band, debt);
        assertEq(IToken(LOOP_TOKEN).balanceOf(address(user)), collateral, "collateral returned");
        assertEq(hook.getPosition(address(user), band).debtETH, 0, "position closed");
    }
}
