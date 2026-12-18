// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {AttackerC, IFS, silicaPools, WBTC} from "./Alkimiya_io_exp.sol";

// Patch verification for the Alkimiya SilicaPools (March 2025) uint128 truncation.
//
// The fix (patch/fix.diff): _collateralizedMint() records `shares.toUint128()` and
// `collateral.toUint128()` (OpenZeppelin SafeCast, already imported by the contract)
// instead of the raw `uint128(...)` casts. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-03-Alkimiya_io_exp --match-path test/Alkimiya_io_patch.sol -vv

interface ISilicaPoolsView {
    function balanceOf(address account, uint256 id) external view returns (uint256);
    function toLongTokenId(bytes32 poolHash) external pure returns (uint256);
    function toShortTokenId(bytes32 poolHash) external pure returns (uint256);
    function hashPool(IFS.PoolParams calldata poolParams) external view returns (bytes32);
    function redeemLong(IFS.PoolParams calldata longParams) external;
}

/// A well-formed index for the functionality test: 8 decimals, fixed shares and balance.
contract HonestIndex {
    uint256 public balance;

    function decimals() external pure returns (uint256) {
        return 8;
    }

    function shares() external pure returns (uint256) {
        return 1e8;
    }

    function setBalance(uint256 b) external {
        balance = b;
    }
}

contract AlkimiyaPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xf3f84ce038442ae4c4dcb6a8ca8bacd7f28c9bde.hex";
    bytes4 constant ON_ERC1155_RECEIVED = 0xf23a6e61; // onERC1155Received(address,address,uint256,uint256,bytes)
    uint256 constant ATTACK_SHARES = uint256(type(uint128).max) + 2;

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_146_340 - 1);
        // anvil_state.json stores a 1-byte placeholder code (0x00) at the ecrecover precompile
        // address(1); on mainnet it has no code. With the placeholder, ERC1155 treats address(1)
        // as a contract and calls onERC1155Received on it when the attack sends its spare
        // shares there; ecrecover returns no data and the transfer reverts. On mainnet that
        // acceptance check is skipped, so answer it the way it passes on-chain.
        vm.mockCall(address(1), abi.encodeWithSelector(ON_ERC1155_RECEIVED), abi.encode(ON_ERC1155_RECEIVED));
        vm.label(silicaPools, "SilicaPools");
        vm.label(WBTC, "WBTC");
    }

    function _applyPatch() internal {
        vm.etch(silicaPools, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already holds code at the test's first CREATE address (the PoC's own
    /// testPoC() fails with CreateCollision for that reason), so deploy with CREATE2.
    function _deployAttacker() internal returns (AttackerC) {
        return new AttackerC{salt: bytes32(uint256(0xA1C1))}();
    }

    /// Control: the unpatched contract pays out more WBTC than the attacker put in.
    function test_vulnerable_truncatedSharesDrainPool() public {
        uint256 poolBefore = IFS(WBTC).balanceOf(silicaPools);
        AttackerC attC = _deployAttacker();
        vm.prank(attacker);
        attC.attack();
        uint256 profit = IFS(WBTC).balanceOf(address(attC));
        uint256 poolAfter = IFS(WBTC).balanceOf(silicaPools);
        emit log_named_decimal_uint("vulnerable: attacker profit (WBTC)", profit, 8);
        emit log_named_decimal_uint("vulnerable: SilicaPools WBTC lost", poolBefore - poolAfter, 8);
        assertEq(profit, 114_015_390, "attacker profit");
        assertEq(poolBefore - poolAfter, profit, "pool loses exactly the profit");
    }

    /// The patched contract: the same attack reverts at the checked cast; nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 poolBefore = IFS(WBTC).balanceOf(silicaPools);
        AttackerC attC = _deployAttacker();
        vm.prank(attacker);
        vm.expectRevert(
            abi.encodeWithSignature("SafeCastOverflowedUintDowncast(uint8,uint256)", uint8(128), ATTACK_SHARES)
        );
        attC.attack();
        emit log_named_decimal_uint("patched: attacker WBTC", IFS(WBTC).balanceOf(address(attC)), 8);
        emit log_named_decimal_uint("patched: SilicaPools WBTC before", poolBefore, 8);
        emit log_named_decimal_uint("patched: SilicaPools WBTC after", IFS(WBTC).balanceOf(silicaPools), 8);
        assertEq(IFS(WBTC).balanceOf(address(attC)), 0, "attacker gains nothing");
        assertEq(IFS(WBTC).balanceOf(silicaPools), poolBefore, "pool WBTC unchanged");
    }

    /// The patch keeps minting and redemption working for an in-range share count, and the
    /// pool pays out exactly the collateral that was deposited.
    function test_patched_mintAndRedeemStillWork() public {
        _applyPatch();
        HonestIndex index = new HonestIndex();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 shares = 3e8; // 3 shares at 8 decimals
        deal(WBTC, alice, 1e8);

        IFS.PoolParams memory params =
            IFS.PoolParams(10, 20, address(index), uint48(block.timestamp), uint48(block.timestamp + 1 days), WBTC);
        uint256 poolBefore = IFS(WBTC).balanceOf(silicaPools);

        vm.startPrank(alice);
        IFS(WBTC).approve(silicaPools, type(uint256).max);
        IFS(silicaPools).collateralizedMint(params, bytes32(0), shares, alice, bob);
        vm.stopPrank();

        bytes32 poolHash = ISilicaPoolsView(silicaPools).hashPool(params);
        uint256 longId = ISilicaPoolsView(silicaPools).toLongTokenId(poolHash);
        uint256 shortId = ISilicaPoolsView(silicaPools).toShortTokenId(poolHash);
        uint256 collateral = 1e8 - IFS(WBTC).balanceOf(alice);
        assertEq(collateral, 30, "collateral = (cap - floor) * shares / 1e8");
        assertEq(ISilicaPoolsView(silicaPools).balanceOf(alice, longId), shares, "alice holds the long side");
        assertEq(ISilicaPoolsView(silicaPools).balanceOf(bob, shortId), shares, "bob holds the short side");

        IFS(silicaPools).startPool(params);
        index.setBalance(15); // balance change per share 15 / 1 = 15: half-way between floor and cap
        vm.warp(block.timestamp + 1 days);
        IFS(silicaPools).endPool(params);

        vm.prank(alice);
        ISilicaPoolsView(silicaPools).redeemLong(params);
        vm.prank(bob);
        IFS(silicaPools).redeemShort(params);

        uint256 aliceOut = IFS(WBTC).balanceOf(alice) - (1e8 - collateral);
        uint256 bobOut = IFS(WBTC).balanceOf(bob);
        emit log_named_uint("patched: collateral deposited", collateral);
        emit log_named_uint("patched: long payout", aliceOut);
        emit log_named_uint("patched: short payout", bobOut);
        assertEq(aliceOut + bobOut, collateral, "redemptions pay out exactly the collateral");
        assertGt(aliceOut, 0, "long side is paid");
        assertGt(bobOut, 0, "short side is paid");
        assertEq(IFS(WBTC).balanceOf(silicaPools), poolBefore, "pool returns to its prior balance");
    }
}
