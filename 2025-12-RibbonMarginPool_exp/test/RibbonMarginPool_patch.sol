// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Ribbon MarginPool expiry-price drain (Dec 2025).
//
// The fix (patch/fix.diff): Oracle.getExpiryPrice / setExpiryPrice / disputeExpiryPrice
// revert when a non-stable expiry price is above 1e15 ($10,000,000 at the 1e8-USD
// scale). The patched runtime in patch/runtime/<address>.hex is that source
// compiled with the on-chain Oracle's compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-12-RibbonMarginPool_exp -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
}

interface IController {
    enum ActionType {
        OpenVault,
        MintShortOption,
        BurnShortOption,
        DepositLongOption,
        WithdrawLongOption,
        DepositCollateral,
        WithdrawCollateral,
        SettleVault,
        Redeem,
        Call,
        Liquidate
    }

    struct ActionArgs {
        ActionType actionType;
        address owner;
        address secondAddress;
        address asset;
        uint256 vaultId;
        uint256 amount;
        uint256 index;
        bytes data;
    }

    function operate(ActionArgs[] memory actions) external;
}

interface IOracle {
    function getExpiryPrice(address asset, uint256 expiry) external view returns (uint256 price, bool isFinalized);
    function getPricer(address asset) external view returns (address);
    function setExpiryPrice(address asset, uint256 expiry, uint256 price) external;
    function isLockingPeriodOver(address asset, uint256 expiry) external view returns (bool);
}

interface IOtoken {
    function getOtokenDetails()
        external
        view
        returns (
            address collateral,
            address underlying,
            address strike,
            uint256 strikePrice,
            uint256 expiry,
            bool isPut
        );
}

contract RibbonMarginPoolPatchTest is Test {
    address constant ATTACK_C = 0x4BFD5C65082171DF83fD0fBBe54aa74909529b2c;
    address constant CONTROLLER = 0x4bec71A4Ac41eE9761440F6921DD17bA1C1213B1;
    address constant MARGIN_POOL = 0x3c212A044760DE5a529B3Ba59363ddeCcc2210bE;
    address constant ORACLE = 0xb5711dAeC960c9487d95bA327c570a7cCE4982c0;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;

    address constant O_STETH = 0x8eccaCbc1147fc7eDc52bae135bd54F5f1950255;
    address constant O_AAVE = 0x4403Dee117606fe19a0A6adfF6dB1bde5C0B2Cf1;
    address constant O_LINK = 0x9c7B06C2Ccd510812e9C7f63EAa4d7656E49bD4e;
    address constant O_PAXG = 0x8C2d0b5A5dfe9067B0e351B3302d272b6376A6e7;

    uint256 constant BLOCK_AFTER_SETUP = 23995263;
    string constant PATCHED_RUNTIME = "patch/runtime/0xb5711daec960c9487d95ba327c570a7cce4982c0.hex";

    struct Balances {
        uint256 weth;
        uint256 usdc;
        uint256 wsteth;
        uint256 wbtc;
    }

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", BLOCK_AFTER_SETUP);
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(ORACLE, code);
    }

    function _redeemBatch() internal pure returns (IController.ActionArgs[] memory actions) {
        actions = new IController.ActionArgs[](4);
        actions[0] = _redeem(O_STETH, 2999);
        actions[1] = _redeem(O_AAVE, 66801);
        actions[2] = _redeem(O_LINK, 126623);
        actions[3] = _redeem(O_PAXG, 550);
    }

    function _redeem(address otoken, uint256 amount) internal pure returns (IController.ActionArgs memory a) {
        a = IController.ActionArgs({
            actionType: IController.ActionType.Redeem,
            owner: address(0),
            secondAddress: ATTACK_C,
            asset: otoken,
            vaultId: 0,
            amount: amount,
            index: 0,
            data: ""
        });
    }

    function _balances(address who) internal view returns (Balances memory b) {
        b.weth = IERC20Like(WETH).balanceOf(who);
        b.usdc = IERC20Like(USDC).balanceOf(who);
        b.wsteth = IERC20Like(WSTETH).balanceOf(who);
        b.wbtc = IERC20Like(WBTC).balanceOf(who);
    }

    function _logBalances(string memory tag, Balances memory b) internal {
        emit log_named_decimal_uint(string.concat(tag, " WETH"), b.weth, 18);
        emit log_named_decimal_uint(string.concat(tag, " USDC"), b.usdc, 6);
        emit log_named_decimal_uint(string.concat(tag, " wstETH"), b.wsteth, 18);
        emit log_named_decimal_uint(string.concat(tag, " WBTC"), b.wbtc, 8);
    }

    /// Control: the unpatched oracle still settles the poisoned prices and the pool pays.
    function test_vulnerable_redeemDrainsPool() public {
        address[4] memory otokens = [O_STETH, O_AAVE, O_LINK, O_PAXG];
        for (uint256 i; i < otokens.length; i++) {
            (address collateral, address underlying, address strike,, uint256 expiry,) =
                IOtoken(otokens[i]).getOtokenDetails();
            (uint256 uPrice, bool uFin) = IOracle(ORACLE).getExpiryPrice(underlying, expiry);
            (uint256 sPrice, bool sFin) = IOracle(ORACLE).getExpiryPrice(strike, expiry);
            (uint256 cPrice, bool cFin) = IOracle(ORACLE).getExpiryPrice(collateral, expiry);
            emit log_named_address("otoken", otokens[i]);
            emit log_named_address("underlying", underlying);
            emit log_named_uint("underlying expiry", uPrice);
            emit log_named_uint("underlying finalized", uFin ? 1 : 0);
            emit log_named_address("strike", strike);
            emit log_named_uint("strike expiry", sPrice);
            emit log_named_uint("strike finalized", sFin ? 1 : 0);
            emit log_named_address("collateral", collateral);
            emit log_named_uint("collateral expiry", cPrice);
            emit log_named_uint("collateral finalized", cFin ? 1 : 0);
        }

        Balances memory attackerBefore = _balances(ATTACK_C);
        Balances memory poolBefore = _balances(MARGIN_POOL);

        vm.prank(ATTACK_C);
        IController(CONTROLLER).operate(_redeemBatch());

        Balances memory attackerAfter = _balances(ATTACK_C);
        Balances memory poolAfter = _balances(MARGIN_POOL);
        _logBalances("vulnerable attacker gained", _delta(attackerAfter, attackerBefore));
        _logBalances("vulnerable pool lost", _delta(poolBefore, poolAfter));

        assertGt(attackerAfter.weth - attackerBefore.weth, 299 ether, "WETH drained");
        assertGt(attackerAfter.wsteth - attackerBefore.wsteth, 300 ether, "wstETH drained");
        assertGt(attackerAfter.usdc - attackerBefore.usdc, 100_000e6, "USDC drained");
        assertGt(attackerAfter.wbtc - attackerBefore.wbtc, 2e8, "WBTC drained");
        assertEq(poolBefore.weth - poolAfter.weth, attackerAfter.weth - attackerBefore.weth, "WETH left the pool");
    }

    /// The same redeem reverts, and MarginPool's collateral does not move.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (, address underlying,,, uint256 expiry,) = IOtoken(O_STETH).getOtokenDetails();

        Balances memory attackerBefore = _balances(ATTACK_C);
        Balances memory poolBefore = _balances(MARGIN_POOL);

        // Direct read: the stored stETH quote is 324615015093 * 1e7.
        vm.expectRevert(bytes("Oracle: expiry price scale"));
        IOracle(ORACLE).getExpiryPrice(underlying, expiry);

        vm.expectRevert(bytes("Oracle: expiry price scale"));
        vm.prank(ATTACK_C);
        IController(CONTROLLER).operate(_redeemBatch());

        Balances memory attackerAfter = _balances(ATTACK_C);
        Balances memory poolAfter = _balances(MARGIN_POOL);
        assertEq(attackerAfter.weth, attackerBefore.weth, "attacker WETH unchanged");
        assertEq(attackerAfter.usdc, attackerBefore.usdc, "attacker USDC unchanged");
        assertEq(attackerAfter.wsteth, attackerBefore.wsteth, "attacker wstETH unchanged");
        assertEq(attackerAfter.wbtc, attackerBefore.wbtc, "attacker WBTC unchanged");
        assertEq(poolAfter.weth, poolBefore.weth, "pool WETH unchanged");
        assertEq(poolAfter.usdc, poolBefore.usdc, "pool USDC unchanged");
        assertEq(poolAfter.wsteth, poolBefore.wsteth, "pool wstETH unchanged");
        assertEq(poolAfter.wbtc, poolBefore.wbtc, "pool WBTC unchanged");
    }

    /// Honest 1e8-USD quotes still read, and a pricer can still publish one.
    /// The ×1e7 stETH quote is rejected at submission.
    function test_patched_saneExpiryPriceAccepted() public {
        _applyPatch();
        (address collateral, address underlying,,, uint256 expiry,) = IOtoken(O_STETH).getOtokenDetails();
        assertEq(collateral, WETH, "stETH series collateral");

        (uint256 wethPrice, bool wethFinal) = IOracle(ORACLE).getExpiryPrice(WETH, expiry);
        emit log_named_uint("WETH expiry price", wethPrice);
        assertTrue(wethFinal, "WETH expiry finalized");
        assertEq(wethPrice, 325_067_723_600, "honest WETH quote still readable");

        (,,,, uint256 paxgExpiry,) = IOtoken(O_PAXG).getOtokenDetails();
        (uint256 wbtcPrice, bool wbtcFinal) = IOracle(ORACLE).getExpiryPrice(WBTC, paxgExpiry);
        emit log_named_uint("WBTC expiry price", wbtcPrice);
        assertTrue(wbtcFinal, "WBTC expiry finalized");
        assertEq(wbtcPrice, 9_244_049_156_800, "honest WBTC quote still under the cap");

        uint256 saneExpiry = 1_600_000_003;
        uint256 sanePrice = 324_615_015_093; // poisoned stETH quote / 1e7
        assertTrue(IOracle(ORACLE).isLockingPeriodOver(underlying, saneExpiry), "locking period");
        (uint256 existing,) = IOracle(ORACLE).getExpiryPrice(underlying, saneExpiry);
        assertEq(existing, 0, "expiry slot must be empty");

        address pricer = IOracle(ORACLE).getPricer(underlying);
        vm.prank(pricer);
        IOracle(ORACLE).setExpiryPrice(underlying, saneExpiry, sanePrice);

        (uint256 stored,) = IOracle(ORACLE).getExpiryPrice(underlying, saneExpiry);
        emit log_named_uint("sane stored price", stored);
        assertEq(stored, sanePrice, "1e8-scale expiry price is stored and readable");

        vm.prank(pricer);
        vm.expectRevert(bytes("Oracle: expiry price scale"));
        IOracle(ORACLE).setExpiryPrice(underlying, saneExpiry + 1, sanePrice * 10_000_000);
    }

    function _delta(Balances memory hi, Balances memory lo) internal pure returns (Balances memory d) {
        d.weth = hi.weth - lo.weth;
        d.usdc = hi.usdc - lo.usdc;
        d.wsteth = hi.wsteth - lo.wsteth;
        d.wbtc = hi.wbtc - lo.wbtc;
    }
}
