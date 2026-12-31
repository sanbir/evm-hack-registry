// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.9;

import {IERC20} from '../../../../@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {IERC4626} from '../../../base/interfaces/IERC4626.sol';
import {ILendingModule} from '../interfaces/ILendingModule.sol';
import {ILendingStorageManager} from '../interfaces/ILendingStorageManager.sol';
import {SafeERC20} from '../../../../@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol';
import {SynthereumPoolMigrationFrom} from '../../../synthereum-pool/common/migration/PoolMigrationFrom.sol';

contract MorphoModule is ILendingModule {
  using SafeERC20 for IERC20;
  using SafeERC20 for IERC4626;

  function deposit(
    ILendingStorageManager.PoolStorage calldata _poolData,
    bytes calldata,
    uint256 _amount
  )
    external
    override
    returns (
      uint256 totalInterest,
      uint256 tokensOut,
      uint256 tokensTransferred
    )
  {
    IERC20 collateral = IERC20(_poolData.collateral);
    require(collateral.balanceOf(address(this)) >= _amount, 'Wrong balance');

    IERC4626 vaultToken = IERC4626(_poolData.interestBearingToken);
    uint256 totalPrevDeposit;
    (totalInterest, totalPrevDeposit) = calculateGeneratedInterest(
      msg.sender,
      _poolData,
      0,
      vaultToken,
      true
    );

    collateral.safeIncreaseAllowance(address(vaultToken), _amount);
    tokensTransferred = vaultToken.deposit(_amount, msg.sender);

    tokensOut =
      vaultToken.convertToAssets(vaultToken.balanceOf(msg.sender)) -
      totalPrevDeposit -
      totalInterest;
  }

  function withdraw(
    ILendingStorageManager.PoolStorage calldata _poolData,
    address _pool,
    bytes calldata,
    uint256 _vaultTokenAmount,
    address _recipient
  )
    external
    override
    returns (
      uint256 totalInterest,
      uint256 tokensOut,
      uint256 tokensTransferred
    )
  {
    IERC4626 vaultToken = IERC4626(_poolData.interestBearingToken);

    uint256 totalPrevDeposit;

    (totalInterest, totalPrevDeposit) = calculateGeneratedInterest(
      _pool,
      _poolData,
      _vaultTokenAmount,
      vaultToken,
      false
    );

    tokensTransferred = vaultToken.redeem(
      _vaultTokenAmount,
      _recipient,
      address(this)
    );

    tokensOut =
      totalPrevDeposit +
      totalInterest -
      vaultToken.convertToAssets(vaultToken.balanceOf(_pool));
  }

  function totalTransfer(
    address _oldPool,
    address _newPool,
    address,
    address _interestToken,
    bytes calldata
  )
    external
    override
    returns (uint256 prevTotalCollateral, uint256 actualTotalCollateral)
  {
    prevTotalCollateral = IERC4626(_interestToken).maxWithdraw(_oldPool);

    SynthereumPoolMigrationFrom(_oldPool).migrateTotalFunds(_newPool);

    actualTotalCollateral = IERC4626(_interestToken).maxWithdraw(_newPool);
  }

  function claimRewards(
    bytes calldata _lendingArgs,
    address,
    address _interestToken,
    address _recipient
  ) external override {
    address[] memory tokens = abi.decode(_lendingArgs, (address[]));
    uint256 tokensNumber = tokens.length;
    if (tokensNumber > 0) {
      for (uint256 j = 0; j < tokensNumber; ) {
        require(tokens[j] != _interestToken, 'Wrong reward token');
        uint256 amount = IERC20(tokens[j]).balanceOf(address(this));
        if (amount > 0) {
          IERC20(tokens[j]).safeTransfer(_recipient, amount);
        }
        unchecked {
          j++;
        }
      }
    }
  }

  function getUpdatedInterest(
    address _poolAddress,
    ILendingStorageManager.PoolStorage calldata _poolData,
    bytes calldata
  ) external view override returns (uint256 totalInterest) {
    (totalInterest, ) = calculateGeneratedInterest(
      _poolAddress,
      _poolData,
      0,
      IERC4626(_poolData.interestBearingToken),
      true
    );
  }

  function getAccumulatedInterest(
    address _poolAddress,
    ILendingStorageManager.PoolStorage calldata _poolData,
    bytes calldata
  ) external view override returns (uint256 totalInterest) {
    (totalInterest, ) = calculateGeneratedInterest(
      _poolAddress,
      _poolData,
      0,
      IERC4626(_poolData.interestBearingToken),
      true
    );
  }

  function getInterestBearingToken(address, bytes calldata)
    external
    pure
    override
    returns (address)
  {
    revert('Vault not unique');
  }

  function collateralToInterestToken(
    uint256 _collateralAmount,
    address,
    address _interestToken,
    bytes calldata
  ) external view override returns (uint256) {
    return IERC4626(_interestToken).previewWithdraw(_collateralAmount);
  }

  function interestTokenToCollateral(
    uint256 _interestTokenAmount,
    address,
    address _interestToken,
    bytes calldata
  ) external view override returns (uint256 collateralAmount) {
    return IERC4626(_interestToken).previewRedeem(_interestTokenAmount);
  }

  function calculateGeneratedInterest(
    address _poolAddress,
    ILendingStorageManager.PoolStorage calldata _pool,
    uint256 _vaultTokenAmount,
    IERC4626 _vaultToken,
    bool _isDeposit
  )
    internal
    view
    returns (uint256 totalInterestGenerated, uint256 totalPrevDeposit)
  {
    // Value the pool's position by its vault shares. maxWithdraw() is capped by the
    // liquidity the vault can pull right now, which a flash loan can push to zero.
    uint256 poolCollatBalance =
      _vaultToken.convertToAssets(_vaultToken.balanceOf(_poolAddress));

    poolCollatBalance = _isDeposit
      ? poolCollatBalance
      : poolCollatBalance + _vaultToken.previewRedeem(_vaultTokenAmount);

    totalPrevDeposit =
      _pool.collateralDeposited +
      _pool.unclaimedDaoCommission +
      _pool.unclaimedDaoJRT;

    totalInterestGenerated = poolCollatBalance > totalPrevDeposit
      ? (poolCollatBalance - totalPrevDeposit)
      : 0;
  }
}
