// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

// Patched Options: _exercise redeems option.lockedAmount to the options
// contract, pays profit to the user, and returns any remainder to the pool
// (Buffer PR #7). Pool, config, and the Playground Exploit otherwise match
// the original PoC.
import "../patch/src/test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex.sol";
import "../src/core/OptionsConfig.sol";
import "../src/interfaces/Interfaces.sol";

// Patch verification for finding 55634 (BufferBinaryPool locks the unpaid
// remainder of an early exercise). The control (the remainder stays locked on
// the original code) is the PoC's own test,
// test/55634-h-02-bufferbinarypool-can-permanently-lock-funds-on-early-ex_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55634PatchTest is Test {
    MockUSDC internal usdc;
    BufferBinaryPool internal pool;
    BufferBinaryOptions internal options;
    OptionsConfig internal config;

    address internal constant LP = address(0x11);
    address internal constant TRADER = address(0x22);
    address internal constant SF_SINK = address(0x5E77);

    uint256 internal constant LP_LIQUIDITY = 1_000e6;

    function _deployStack() internal {
        usdc = new MockUSDC();
        pool = new BufferBinaryPool(ERC20(address(usdc)), 0);
        config = new OptionsConfig(pool);
        options = new BufferBinaryOptions();

        options.initialize(
            ERC20(address(usdc)),
            ILiquidityPool(address(pool)),
            IOptionsConfig(address(config)),
            IReferralStorage(address(new ReferralDouble())),
            IBufferBinaryOptions.AssetCategory.Crypto,
            "ETH",
            "USD"
        );

        config.setIV(10_000);
        config.setSettlementFeeDisbursalContract(SF_SINK);
        config.setOptionStorageContract(address(new OptionStorageDouble()));
        config.setPoolOIStorageContract(address(new PoolOIStorageDouble()));
        config.setBoosterContract(address(new BoosterDouble()));

        pool.grantRole(pool.OPTION_ISSUER_ROLE(), address(options));
        options.grantRole(options.ROUTER_ROLE(), address(this));
        options.approvePoolToTransferTokenX();

        usdc.mint(LP, LP_LIQUIDITY);
        vm.startPrank(LP);
        usdc.approve(address(pool), type(uint256).max);
        pool.provide(LP_LIQUIDITY, 0);
        vm.stopPrank();
    }

    function _openOption(uint256 amount, uint256 totalFee, uint256 queuedTime, uint256 period)
        internal
        returns (uint256 optionId)
    {
        usdc.mint(address(options), totalFee);
        IBufferBinaryOptions.OptionParams memory p = IBufferBinaryOptions.OptionParams({
            strike: 1_000e8,
            amount: amount,
            period: period,
            allowPartialFill: false,
            totalFee: totalFee,
            user: TRADER,
            referralCode: "",
            baseSettlementFeePercentage: 0
        });
        optionId = options.createFromRouter(p, queuedTime);
    }

    /// Same early-exercise path as the PoC, patched Options: the Playground
    /// Exploit reverts on its stuck-lock check, lockedAmount returns to 0, and
    /// the LP can withdraw the full share.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("no funds locked"));
        exploit.run();

        _deployStack();

        uint256 amount = 100e6;
        uint256 totalFee = 60e6;
        uint256 queuedTime = 1_000;
        uint256 period = 3_600;
        uint256 optionId = _openOption(amount, totalFee, queuedTime, period);

        uint256 traderBefore = usdc.balanceOf(TRADER);
        options.unlock(optionId, 1_000e8, queuedTime + 1_800, true);
        uint256 profit = usdc.balanceOf(TRADER) - traderBefore;

        assertGt(profit, 0, "profit must be > 0");
        assertLt(profit, amount, "early exercise must be a PARTIAL payout");
        assertEq(pool.lockedAmount(), 0, "full option size unlocked");
        assertEq(usdc.balanceOf(address(options)), 0, "options contract holds no leftover payout");

        uint256 available = pool.availableBalance();
        uint256 lpShare = pool.shareOf(LP);
        assertEq(lpShare, available, "LP share is fully withdrawable");

        uint256 lpBefore = usdc.balanceOf(LP);
        vm.prank(LP);
        pool.withdraw(lpShare);
        assertEq(usdc.balanceOf(LP) - lpBefore, lpShare, "LP withdrew the full share");
        assertEq(pool.lockedAmount(), 0, "nothing left locked");

        emit log_named_uint("patched partial profit paid (USDC 1e6)", profit);
        emit log_named_uint("patched lockedAmount after early exercise", pool.lockedAmount());
        emit log_named_uint("patched LP withdrawn (USDC 1e6)", lpShare);
    }

    /// Honest flows still work: provide, a full exercise pays the whole locked
    /// amount, and a second LP can withdraw after an early exercise.
    function test_patched_earlyAndFullExerciseStillPayAndUnlock() public {
        _deployStack();

        uint256 amount = 100e6;
        uint256 totalFee = 60e6;
        uint256 queuedTime = 1_000;
        uint256 period = 3_600;

        uint256 earlyId = _openOption(amount, totalFee, queuedTime, period);
        uint256 traderBefore = usdc.balanceOf(TRADER);
        options.unlock(earlyId, 1_000e8, queuedTime + 1_800, true);
        uint256 earlyProfit = usdc.balanceOf(TRADER) - traderBefore;
        assertGt(earlyProfit, 0, "early profit");
        assertLt(earlyProfit, amount, "early profit is partial");
        assertEq(pool.lockedAmount(), 0, "early exercise unlocks all");

        uint256 fullId = _openOption(amount, totalFee, queuedTime + 10, period);
        (, , , , , uint256 expiration, , ) = options.options(fullId);
        traderBefore = usdc.balanceOf(TRADER);
        options.unlock(fullId, 1_500e8, expiration, true);
        uint256 fullProfit = usdc.balanceOf(TRADER) - traderBefore;
        assertEq(fullProfit, amount, "full exercise pays the whole locked amount");
        assertEq(pool.lockedAmount(), 0, "full exercise unlocks all");

        uint256 lpShare = pool.shareOf(LP);
        vm.prank(LP);
        pool.withdraw(lpShare);
        assertEq(usdc.balanceOf(LP), lpShare, "LP withdrew after both exercises");
        assertGt(lpShare, 0, "LP still has a share to withdraw");
    }
}
