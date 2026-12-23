// SPDX-License-Identifier: MIT
pragma solidity 0.8.14;

import "forge-std/Test.sol";

import { ERC20Pool }         from "../src/ajna/src/ERC20Pool.sol";
import { ERC20PoolFactory }  from "../src/ajna/src/ERC20PoolFactory.sol";
import { ERC721PoolFactory } from "../src/ajna/src/ERC721PoolFactory.sol";
import { PositionManager }   from "../src/ajna/src/PositionManager.sol";
import { RewardsManager }    from "../patch/src/src/ajna/src/RewardsManager.sol";
import { PoolInfoUtils }     from "../src/ajna/src/PoolInfoUtils.sol";
import { IPool }             from "../src/ajna/src/interfaces/pool/IPool.sol";
import { IPositionManager }  from "../src/ajna/src/interfaces/position/IPositionManager.sol";
import { IPositionManagerOwnerActions } from "../src/ajna/src/interfaces/position/IPositionManagerOwnerActions.sol";

// Compiles the patched playground exploit (imports the patched RewardsManager).
import "../patch/src/test/20074-h-06-the-lender-could-possibly-lose-unclaimed-rewards-in-cas.sol";

/**
 * @title H-06 patch: already-earned AJNA rewards survive bucket bankruptcy
 * @notice The control is the original test_H06_bankrupt_bucket_wipes_already_earned_rewards
 *         on the unmodified RewardsManager. This file deploys the patched manager.
 */
contract AjnaH06PatchTest is Test {
    AjnaToken        internal ajna;
    ERC20PoolFactory internal factory;
    PositionManager  internal positionManager;
    RewardsManager   internal rewards;
    PoolInfoUtils    internal poolUtils;

    MintableToken internal coll;
    MintableToken internal quote;
    ERC20Pool     internal pool;

    uint256 constant I_9_91 = 3696;
    uint256 constant I_9_81 = 3698;
    uint256 constant I_9_72 = 3700;
    uint256 constant I_9_62 = 3702;
    uint256 constant I_9_52 = 3704;

    address internal lender      = makeAddr("lender");
    address internal feeBorrower = makeAddr("feeBorrower");
    address internal badBorrower = makeAddr("badBorrower");

    uint256[] internal stakeIndexes;

    function setUp() public {
        vm.etch(0x0000000000000000000000000000000000000105, vm.getDeployedCode("SettlerActions.sol:SettlerActions"));
        vm.etch(0x0000000000000000000000000000000000000101, vm.getDeployedCode("BorrowerActions.sol:BorrowerActions"));
        vm.etch(0x0000000000000000000000000000000000000102, vm.getDeployedCode("KickerActions.sol:KickerActions"));
        vm.etch(0x0000000000000000000000000000000000000103, vm.getDeployedCode("LenderActions.sol:LenderActions"));
        vm.etch(0x0000000000000000000000000000000000000104, vm.getDeployedCode("TakerActions.sol:TakerActions"));
        vm.etch(0x0000000000000000000000000000000000000106, vm.getDeployedCode("PoolCommons.sol:PoolCommons"));
        vm.etch(0x0000000000000000000000000000000000000107, vm.getDeployedCode("LPActions.sol:LPActions"));
        vm.etch(0x0000000000000000000000000000000000000108, vm.getDeployedCode("PositionNFTSVG.sol:PositionNFTSVG"));

        vm.warp(block.timestamp + 30 weeks);

        ajna            = new AjnaToken();
        factory         = new ERC20PoolFactory(address(ajna));
        positionManager = new PositionManager(factory, new ERC721PoolFactory(address(ajna)));
        rewards         = new RewardsManager(address(ajna), IPositionManager(address(positionManager)));
        poolUtils       = new PoolInfoUtils();
        ajna.mint(address(rewards), 100_000_000 * 1e18);

        coll  = new MintableToken("Collateral", "C");
        quote = new MintableToken("Quote", "Q");
        pool  = ERC20Pool(factory.deployPool(address(coll), address(quote), 0.05 * 1e18));

        stakeIndexes = new uint256[](1);
        stakeIndexes[0] = I_9_91;
    }

    /// Same liquidation as the control. After the top bucket is bankrupt, the
    /// stake-time rewards are still claimable and unstake pays them.
    /// It mirrors the control test's steps; the Playground's Exploit contract
    /// (checkBefore / checkAfterAndUnstake) is replayed by _verify-poc --patch.
    function test_patched_exploitBlocked() public {
        uint256 tokenId = _stakeThroughBurn();
        uint256 rewardBefore = rewards.calculateRewards(tokenId, 1);
        assertGt(rewardBefore, 0, "position should have accrued claimable rewards");

        _bankruptTopBucket();
        (, , uint256 bankruptcyTime, , ) = pool.bucketInfo(I_9_91);
        assertGt(bankruptcyTime, 0, "bucket did not go bankrupt");

        uint256 rewardAfter = rewards.calculateRewards(tokenId, 1);
        assertEq(rewardAfter, rewardBefore, "already-earned rewards survive bankruptcy");
        assertEq(positionManager.getLP(tokenId, I_9_91), 0, "bankrupt LP is still not redeemable");

        uint256 balBefore = ajna.balanceOf(address(this));
        rewards.unstake(tokenId);
        uint256 gained = ajna.balanceOf(address(this)) - balBefore;
        assertEq(gained, rewardBefore, "unstake pays the rewards earned while solvent");

        emit log_named_uint("rewards claimable BEFORE bankruptcy (AJNA)", rewardBefore);
        emit log_named_uint("rewards claimable AFTER  bankruptcy (AJNA)", rewardAfter);
        emit log_named_uint("AJNA rewards received on unstake          ", gained);
    }

    /// Honest path: the bucket never goes bankrupt, and unstake pays the accrued rewards.
    function test_patched_solventUnstakePaysAccruedRewards() public {
        uint256 tokenId = _stakeThroughBurn();
        uint256 rewardBefore = rewards.calculateRewards(tokenId, 1);
        assertGt(rewardBefore, 0, "solvent position accrued rewards");
        assertGt(positionManager.getLP(tokenId, I_9_91), 0, "solvent LP remains");

        uint256 balBefore = ajna.balanceOf(address(this));
        rewards.unstake(tokenId);
        uint256 gained = ajna.balanceOf(address(this)) - balBefore;
        assertEq(gained, rewardBefore, "unstake pays accrued rewards");
        assertGt(positionManager.getLP(tokenId, I_9_91), 0, "LP still tracked after a solvent unstake");

        emit log_named_uint("solvent rewards paid on unstake (AJNA)", gained);
    }

    function _stakeThroughBurn() internal returns (uint256 tokenId) {
        _lenderAdd(I_9_81,  5_000 * 1e18);
        _lenderAdd(I_9_72, 11_000 * 1e18);
        _lenderAdd(I_9_62, 25_000 * 1e18);
        _lenderAdd(I_9_52, 30_000 * 1e18);

        tokenId = _mintMemorialize(2_000 * 1e18);
        positionManager.approve(address(rewards), tokenId);
        rewards.stake(tokenId);

        _drawDebt(feeBorrower, 300 * 1e18, I_9_72, 100 * 1e18);
        _drawDebt(badBorrower, 9_710 * 1e18, I_9_72, 1_000 * 1e18);

        vm.warp(block.timestamp + 400 days);
        pool.updateInterest();
        _repayKickTake(feeBorrower);
        assertEq(IPool(address(pool)).currentBurnEpoch(), 1, "epoch != 1");
        rewards.updateBucketExchangeRatesAndClaim(address(pool), stakeIndexes);
    }

    function _lenderAdd(uint256 index, uint256 amount) internal {
        quote.mint(lender, amount);
        vm.startPrank(lender);
        quote.approve(address(pool), type(uint256).max);
        pool.addQuoteToken(amount, index, type(uint256).max);
        vm.stopPrank();
    }

    function _mintMemorialize(uint256 amount) internal returns (uint256 tokenId) {
        quote.mint(address(this), amount);
        quote.approve(address(pool), type(uint256).max);

        IPositionManagerOwnerActions.MintParams memory mintParams =
            IPositionManagerOwnerActions.MintParams(address(this), address(pool), keccak256("ERC20_NON_SUBSET_HASH"));
        tokenId = positionManager.mint(mintParams);

        pool.addQuoteToken(amount, I_9_91, type(uint256).max);
        (uint256 lp, ) = pool.lenderInfo(I_9_91, address(this));
        uint256[] memory lps = new uint256[](1);
        lps[0] = lp;
        pool.increaseLPAllowance(address(positionManager), stakeIndexes, lps);

        IPositionManagerOwnerActions.MemorializePositionsParams memory mp =
            IPositionManagerOwnerActions.MemorializePositionsParams(tokenId, stakeIndexes);
        positionManager.memorializePositions(mp);
    }

    function _drawDebt(address who, uint256 borrowAmount, uint256 limitIndex, uint256 collateralPledge) internal {
        coll.mint(who, collateralPledge);
        vm.startPrank(who);
        coll.approve(address(pool), type(uint256).max);
        pool.drawDebt(who, borrowAmount, limitIndex, collateralPledge);
        vm.stopPrank();
    }

    function _repayKickTake(address who) internal {
        quote.mint(who, 1_000_000 * 1e18);
        vm.startPrank(who);
        quote.approve(address(pool), type(uint256).max);
        pool.repayDebt(who, type(uint256).max, 0, who, 7388);
        vm.stopPrank();

        pool.kickReserveAuction();
        vm.warp(block.timestamp + 24 hours);
        (, , uint256 claimable, , ) = poolUtils.poolReservesInfo(address(pool));
        ajna.mint(address(this), 900_000_000 * 1e18);
        ajna.approve(address(pool), type(uint256).max);
        pool.takeReserves(claimable);
    }

    function _bankruptTopBucket() internal {
        quote.mint(address(this), 2_000_000 * 1e18);
        quote.approve(address(pool), type(uint256).max);

        pool.kick(badBorrower, 7388);
        vm.warp(block.timestamp + 10 hours);
        pool.take(badBorrower, 1_000 * 1e18, address(this), "");
        pool.settle(badBorrower, 10);
    }
}
