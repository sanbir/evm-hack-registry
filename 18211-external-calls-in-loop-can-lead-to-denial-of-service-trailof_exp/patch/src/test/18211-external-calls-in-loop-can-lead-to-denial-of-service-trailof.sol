// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IApprover { function approve(address spender, uint256 amount) external returns (bool); }

contract FailingAsset is IApprover {
    bool public shouldFail;
    constructor(bool fail_) { shouldFail = fail_; }
    function approve(address, uint256) external view returns (bool) {
        require(!shouldFail, "paused asset");
        return true;
    }
}

contract AaveStrategy {
    address[] public assetsMapped;
    function addAsset(address asset) external { assetsMapped.push(asset); }
    function safeApproveAllTokens() external {
        // FIX: a reverting asset is skipped and reported instead of reverting the whole loop.
        for (uint256 i; i < assetsMapped.length; ++i) {
            try IApprover(assetsMapped[i]).approve(address(this), type(uint256).max) {} catch { emit ApprovalFailed(assetsMapped[i]); }
        }
    }
    event ApprovalFailed(address indexed asset);
    event AssetRemoved(address indexed asset);
    address public immutable governor = msg.sender;
    // FIX: governance can remove an asset (Origin's removePToken), so the list no longer only grows.
    function removeAsset(uint256 index) external {
        require(msg.sender == governor, "Caller is not the Governor");
        require(index < assetsMapped.length, "Invalid index");
        address asset = assetsMapped[index];
        if (index < assetsMapped.length - 1) {
            assetsMapped[index] = assetsMapped[assetsMapped.length - 1];
        }
        assetsMapped.pop();
        emit AssetRemoved(asset);
    }
}

contract Exploit {
    event Proof(bool reverted, uint256 assetCount);
    function run() external {
        AaveStrategy strategy = new AaveStrategy();
        strategy.addAsset(address(new FailingAsset(false)));
        strategy.addAsset(address(new FailingAsset(true)));
        (bool ok,) = address(strategy).call(abi.encodeWithSignature("safeApproveAllTokens()"));
        emit Proof(!ok, 2);
        require(!ok, "unbounded loop remained callable");
    }
}
