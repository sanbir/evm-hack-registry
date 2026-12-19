// SPDX-License-Identifier: MIT
pragma solidity 0.8.14;

import "forge-std/Test.sol";

import { ERC20Pool }        from "../src/ajna/src/ERC20Pool.sol";
import { ERC20PoolFactory } from "../src/ajna/src/ERC20PoolFactory.sol";
import { ERC721PoolFactory }from "../src/ajna/src/ERC721PoolFactory.sol";
import { PositionManager }  from "../src/ajna/src/PositionManager.sol";
import { RewardsManager }   from "../patch/src/src/ajna/src/RewardsManager.sol";
import { PoolInfoUtils }    from "../src/ajna/src/PoolInfoUtils.sol";
import { IPool }            from "../src/ajna/src/interfaces/pool/IPool.sol";
import { IPositionManager } from "../src/ajna/src/interfaces/position/IPositionManager.sol";
import { IPositionManagerOwnerActions } from "../src/ajna/src/interfaces/position/IPositionManagerOwnerActions.sol";
import { Maths }            from "../src/ajna/src/libraries/internal/Maths.sol";

// Compiles the patched playground exploit (it imports the patched RewardsManager).
import "../patch/src/test/20073-h-05-incorrect-calculation-of-the-remaining-updatedrewards-l.sol";

/**
 * @title H-05 patch: an over-cap epoch reward saturates to zero
 * @notice The control is test_H05_cross_pool_underflow_locks_small_pool_stake on the
 *         unmodified RewardsManager. This file deploys the patched manager.
 */
contract AjnaH05PatchTest is Test {
    uint256 internal constant UPDATE_CAP = 0.1 * 1e18;

    AjnaToken         internal ajna;
    ERC20PoolFactory  internal factory;
    PositionManager   internal positionManager;
    RewardsManager    internal rewards;
    PoolInfoUtils     internal poolUtils;

    MintableToken internal collBig;
    MintableToken internal quoteBig;
    MintableToken internal collSmall;
    MintableToken internal quoteSmall;
    ERC20Pool     internal poolBig;
    ERC20Pool     internal poolSmall;

    uint256[] internal depositIndexes;
    address internal borrower = makeAddr("borrower");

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

        collBig    = new MintableToken("CollBig", "CB");
        quoteBig   = new MintableToken("QuoteBig", "QB");
        collSmall  = new MintableToken("CollSmall", "CS");
        quoteSmall = new MintableToken("QuoteSmall", "QS");

        poolBig   = ERC20Pool(factory.deployPool(address(collBig),   address(quoteBig),   0.05 * 1e18));
        poolSmall = ERC20Pool(factory.deployPool(address(collSmall), address(quoteSmall), 0.05 * 1e18));

        depositIndexes = new uint256[](5);
        depositIndexes[0] = 9;
        depositIndexes[1] = 1;
        depositIndexes[2] = 2;
        depositIndexes[3] = 3;
        depositIndexes[4] = 4;
    }

    /// Same two-pool burn as the control, then the same big-pool update. The small
    /// pool's unstake and claimRewards no longer underflow, and the NFT comes back.
    function test_patched_exploitBlocked() public {
        uint256 tokenBig   = _mintMemorializeStake(poolBig,   quoteBig);
        uint256 tokenSmall = _mintMemorializeStake(poolSmall, quoteSmall);

        _drawDebt(poolBig,   collBig,   300 * 1e18);
        _drawDebt(poolSmall, collSmall, 30  * 1e18);
        vm.warp(block.timestamp + 26 weeks);

        uint256 burnBig   = _repayKickTake(poolBig,   quoteBig);
        uint256 burnSmall = _repayKickTake(poolSmall, quoteSmall);
        uint256 capSmall  = Maths.wmul(UPDATE_CAP, burnSmall);

        assertGt(burnBig, burnSmall, "big pool must burn more than small pool");
        assertEq(IPool(address(poolSmall)).currentBurnEpoch(), 1, "small epoch != 1");

        // Honest path, tracker still 0: the same unstake returns the NFT.
        uint256 snap = vm.snapshot();
        assertEq(rewards.updateRewardsClaimed(1), 0, "tracker should start at 0");
        rewards.unstake(tokenSmall);
        assertEq(positionManager.ownerOf(tokenSmall), address(this), "baseline: NFT returned");
        assertLe(rewards.updateRewardsClaimed(1), capSmall, "honest update stays within the small pool cap");
        vm.revertTo(snap);

        rewards.updateBucketExchangeRatesAndClaim(address(poolBig), depositIndexes);
        uint256 trackerAfter = rewards.updateRewardsClaimed(1);
        assertGt(trackerAfter, capSmall, "big-pool update did not push the global tracker above the small cap");

        // The small pool can claim and unstake. The over-cap update adds nothing.
        rewards.claimRewards(tokenSmall, 1);
        assertEq(positionManager.ownerOf(tokenSmall), address(rewards), "claim leaves the NFT staked");
        rewards.unstake(tokenSmall);
        assertEq(positionManager.ownerOf(tokenSmall), address(this), "NFT returned to the staker");
        assertEq(positionManager.ownerOf(tokenBig), address(rewards), "big pool NFT stays staked");
        assertEq(rewards.updateRewardsClaimed(1), trackerAfter, "over-cap update reward is zero");

        emit log_named_uint("big pool AJNA burned      ", burnBig);
        emit log_named_uint("small pool AJNA burned     ", burnSmall);
        emit log_named_uint("global updateRewardsClaimed", trackerAfter);
        emit log_named_uint("small pool per-pool cap    ", capSmall);
    }

    /// The recorded Playground attack: updateRewardsClaimed[1] is seeded to 100 AJNA,
    /// above this pool's cap. run() no longer proves a lock, and unstake returns the NFT.
    function test_patched_playgroundSeedDoesNotLockNft() public {
        Exploit ex = new Exploit();
        RewardsManager rm = ex.rewards();
        uint256 tokenId = ex.tokenId();

        bytes32 slot = keccak256(abi.encode(uint256(1), uint256(3)));
        assertEq(slot, 0xa15bc60c955c405d20d9149c709e2460f1c2d9a497496a7f46004d1772c3054c, "slot");
        vm.store(address(rm), slot, bytes32(uint256(100e18)));

        (,, uint256 burned) = IPool(address(ex.pool())).burnInfo(1);
        uint256 cap = Maths.wmul(UPDATE_CAP, burned);
        assertGt(100e18, cap, "seed is above this pool's update cap");
        assertEq(ex.positionManager().ownerOf(tokenId), address(rm), "NFT staked before the attack");

        vm.expectRevert(bytes("DoS not demonstrated"));
        ex.run();

        // run() rolled back. The seeded tracker is still in place; unstake itself succeeds.
        assertEq(rm.updateRewardsClaimed(1), 100e18, "seed survived the reverted run");
        assertEq(ex.positionManager().ownerOf(tokenId), address(rm), "NFT still staked after the reverted run");

        uint256 ajnaBefore = ex.ajna().balanceOf(address(ex));
        vm.prank(address(ex));
        rm.unstake(tokenId);

        assertEq(ex.positionManager().ownerOf(tokenId), address(ex), "NFT returned");
        assertEq(rm.updateRewardsClaimed(1), 100e18, "seeded epoch pays no further update reward");
        assertEq(ex.ajna().balanceOf(address(ex)), ajnaBefore, "staker received no AJNA from the over-cap update");

        emit log_named_uint("playground pool AJNA burned", burned);
        emit log_named_uint("playground pool update cap ", cap);
        emit log_named_uint("seeded updateRewardsClaimed", 100e18);
    }

    /// Below the cap, the first update still pays the remaining room, not zero and not the raw amount.
    function test_patched_underCapPaysRemainder() public {
        _mintMemorializeStake(poolBig, quoteBig);
        _drawDebt(poolBig, collBig, 300 * 1e18);
        vm.warp(block.timestamp + 26 weeks);
        uint256 burnBig = _repayKickTake(poolBig, quoteBig);
        uint256 capBig = Maths.wmul(UPDATE_CAP, burnBig);
        assertGt(capBig, 1, "cap has room");

        // Natural first update, so we know the uncapped reward is larger than 1 wei.
        uint256 snap = vm.snapshot();
        rewards.updateBucketExchangeRatesAndClaim(address(poolBig), depositIndexes);
        uint256 natural = rewards.updateRewardsClaimed(1);
        assertGt(natural, 1, "uncapped update reward");
        assertLt(natural, capBig, "natural reward is inside the big pool cap");
        vm.revertTo(snap);

        bytes32 slot = keccak256(abi.encode(uint256(1), uint256(3)));
        vm.store(address(rewards), slot, bytes32(capBig - 1));
        rewards.updateBucketExchangeRatesAndClaim(address(poolBig), depositIndexes);
        assertEq(rewards.updateRewardsClaimed(1), capBig, "remainder fills the cap and stops there");

        emit log_named_uint("big pool update cap     ", capBig);
        emit log_named_uint("uncapped update reward  ", natural);
        emit log_named_uint("tracker after remainder ", rewards.updateRewardsClaimed(1));
    }

    function _mintMemorializeStake(ERC20Pool pool, MintableToken quote) internal returns (uint256 tokenId) {
        uint256 mintAmount = 1_000 * 1e18;
        quote.mint(address(this), mintAmount * depositIndexes.length);
        quote.approve(address(pool), type(uint256).max);

        tokenId = positionManager.mint(
            IPositionManagerOwnerActions.MintParams(address(this), address(pool), keccak256("ERC20_NON_SUBSET_HASH"))
        );

        uint256[] memory lpBalances = new uint256[](depositIndexes.length);
        for (uint256 i = 0; i < depositIndexes.length; i++) {
            pool.addQuoteToken(mintAmount, depositIndexes[i], type(uint256).max);
            (lpBalances[i], ) = pool.lenderInfo(depositIndexes[i], address(this));
        }
        pool.increaseLPAllowance(address(positionManager), depositIndexes, lpBalances);
        positionManager.memorializePositions(
            IPositionManagerOwnerActions.MemorializePositionsParams(tokenId, depositIndexes)
        );
        positionManager.approve(address(rewards), tokenId);
        rewards.stake(tokenId);
    }

    function _drawDebt(ERC20Pool pool, MintableToken coll, uint256 borrowAmount) internal {
        uint256 limitIndex = 3;
        uint256 collateralToPledge =
            Maths.wdiv(Maths.wmul(borrowAmount, 1.5 * 1e18), poolUtils.indexToPrice(limitIndex)) + 10 * 1e18;
        coll.mint(borrower, collateralToPledge);
        vm.startPrank(borrower);
        coll.approve(address(pool), type(uint256).max);
        pool.drawDebt(borrower, borrowAmount, limitIndex, collateralToPledge);
        vm.stopPrank();
    }

    function _repayKickTake(ERC20Pool pool, MintableToken quote) internal returns (uint256 burned) {
        quote.mint(borrower, 1_000_000 * 1e18);
        vm.startPrank(borrower);
        quote.approve(address(pool), type(uint256).max);
        pool.repayDebt(borrower, type(uint256).max, 0, borrower, 7388);
        vm.stopPrank();

        pool.kickReserveAuction();
        vm.warp(block.timestamp + 24 hours);

        (,, uint256 claimable,,) = poolUtils.poolReservesInfo(address(pool));
        ajna.mint(address(this), 900_000_000 * 1e18);
        ajna.approve(address(pool), type(uint256).max);
        pool.takeReserves(claimable);

        (,, burned) = IPool(address(pool)).burnInfo(IPool(address(pool)).currentBurnEpoch());
    }
}
