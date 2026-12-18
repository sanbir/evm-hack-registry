// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {
    XLootStakingAttack,
    ATTACKER,
    STAKING_PROXY,
    XLOOT
} from "./XLootStaking_exp.sol";

// Patch verification for the xLOOT Staking duplicate-id over-claim (Apr 2026).
//
// The fix (patch/fix.diff): Staking._redeemable() reverts with "Duplicate xLoot" when an id
// repeats an earlier entry of the same xloots array, so each owned NFT adds its unredeemed
// epochs to `claimable` at most once per call. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/Staking.sol) compiled
// with the on-chain implementation's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// The staking proxy delegatecalls into that implementation address.
//
// Run offline: _shared/run_poc.sh 2026-04-XLootStaking_exp --match-path test/XLootStaking_patch.sol -vv

struct EpocView {
    uint256 time;
    uint256 ppt;
    uint256 epp;
    uint256 epn;
    uint256 value;
}

interface IStakingView {
    function redeem(uint256[] calldata xloots) external;
    function claimableOf(address account, uint256[] calldata xloots)
        external
        view
        returns (uint256 claimable, uint256 bonusAmount, uint256 duration);
    function nextEpoc() external view returns (EpocView memory);
    function epoc(uint256 id) external view returns (EpocView memory);
    function nextEpocId() external view returns (uint256);
    function xLootNextReem(uint256 xlootId) external view returns (uint256);
}

interface IXLootNft {
    function ownerOf(uint256 id) external view returns (address);
    function transferFrom(address from, address to, uint256 id) external;
}

contract XLootStakingPatchTest is Test {
    address constant IMPL = 0xf3A3648bB1Da9D3aeA107da77E6f5bA9Cf313127; // Staking implementation
    IStakingView constant STAKING = IStakingView(STAKING_PROXY);
    IXLootNft constant NFT = IXLootNft(XLOOT);
    string constant PATCHED_RUNTIME = "patch/runtime/0xf3a3648bb1da9d3aea107da77e6f5ba9cf313127.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 24_885_767);
        vm.label(STAKING_PROXY, "xLOOT Staking Proxy");
        vm.label(IMPL, "Staking implementation");
        vm.label(XLOOT, "xLOOT NFT");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _ids() internal pure returns (uint256[] memory ids) {
        ids = new uint256[](7);
        ids[0] = 128;
        ids[1] = 144;
        ids[2] = 145;
        ids[3] = 195;
        ids[4] = 49;
        ids[5] = 51;
        ids[6] = 52;
    }

    /// Same staging as the PoC: move the 7 NFTs to a fresh XLootStakingAttack and warp to the
    /// pending epoch's time so the flash-loaned ETH commits it.
    function _stageAttack() internal returns (XLootStakingAttack attack) {
        uint256[] memory ids = _ids();
        // CREATE2: the fork state already has code at this test's first CREATE address
        // (the original testExploit fails with CreateCollision there).
        attack = new XLootStakingAttack{salt: bytes32(uint256(0x1007))}(ATTACKER, ids);
        vm.startPrank(ATTACKER);
        for (uint256 i = 0; i < ids.length; ++i) {
            NFT.transferFrom(ATTACKER, address(attack), ids[i]);
        }
        vm.stopPrank();
        vm.warp(STAKING.nextEpoc().time);
    }

    /// Control: on the original implementation the duplicated ids pay ~1,085 epoch rewards.
    function test_vulnerable_duplicateIdsOverClaim() public {
        XLootStakingAttack attack = _stageAttack();
        uint256 poolBefore = STAKING_PROXY.balance;
        uint256 attackerBefore = ATTACKER.balance;
        attack.run();
        uint256 profit = ATTACKER.balance - attackerBefore;
        uint256 poolLoss = poolBefore - STAKING_PROXY.balance; // net of the 2.1 ETH the attack sent in
        emit log_named_decimal_uint("vulnerable: attacker profit ETH", profit, 18);
        emit log_named_decimal_uint("vulnerable: staking pool net loss ETH", poolLoss, 18);
        emit log_named_decimal_uint("vulnerable: epoch epn", STAKING.epoc(STAKING.nextEpocId() - 1).epn, 18);
        assertGt(profit, 4 ether, "vulnerable Staking should over-pay");
        assertGt(poolLoss, 4 ether, "the staking pool pays for it");
    }

    /// Patched: the same attack reverts with "Duplicate xLoot"; no ETH leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        XLootStakingAttack attack = _stageAttack();
        uint256[] memory ids = _ids();
        uint256 poolBefore = STAKING_PROXY.balance;
        uint256 attackerBefore = ATTACKER.balance;
        uint256 epocBefore = STAKING.nextEpocId();

        vm.expectRevert(bytes("Duplicate xLoot"));
        attack.run();

        emit log_named_decimal_uint("patched: staking pool ETH before", poolBefore, 18);
        emit log_named_decimal_uint("patched: staking pool ETH after", STAKING_PROXY.balance, 18);
        emit log_named_decimal_uint("patched: attacker gain ETH", ATTACKER.balance - attackerBefore, 18);
        assertEq(STAKING_PROXY.balance, poolBefore, "no ETH may leave the staking pool");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(STAKING.nextEpocId(), epocBefore, "whole attack rolled back");
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(STAKING.xLootNextReem(ids[i]), epocBefore - 1, "no reward claimed for any id");
        }
    }

    /// Patched: an honest holder redeeming its distinct ids (unsorted) is paid exactly once
    /// per id and epoch; a second redeem pays nothing; a repeated id is rejected.
    function test_patched_distinctIdsRedeemOncePerId() public {
        _applyPatch();
        uint256[] memory ids = _ids();
        uint256 fromEpoc = STAKING.xLootNextReem(ids[0]);

        // Commit the pending epoch the normal way: revenue arrives after the epoch time.
        vm.warp(STAKING.nextEpoc().time);
        address revenue = makeAddr("revenue");
        vm.deal(revenue, 2.1 ether);
        vm.prank(revenue);
        (bool ok,) = STAKING_PROXY.call{value: 2.1 ether}("");
        assertTrue(ok, "revenue deposit");
        uint256 nextId = STAKING.nextEpocId();
        assertEq(nextId, fromEpoc + 2, "epoch committed");

        uint256 perId;
        for (uint256 j = fromEpoc; j < nextId; ++j) {
            perId += STAKING.epoc(j).epn;
        }
        assertGt(perId, 0, "the new epoch pays xLOOT holders");

        (uint256 claimable, uint256 bonus,) = STAKING.claimableOf(ATTACKER, ids);
        assertEq(claimable, ids.length * perId, "preview: one reward per id");
        assertEq(bonus, 0);

        uint256 before = ATTACKER.balance;
        vm.prank(ATTACKER);
        STAKING.redeem(ids);
        emit log_named_decimal_uint("patched: honest redeem of 7 ids ETH", ATTACKER.balance - before, 18);
        assertEq(ATTACKER.balance - before, ids.length * perId, "paid exactly 7 x epn");
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(STAKING.xLootNextReem(ids[i]), nextId, "cursor advanced");
        }

        // Already redeemed: a second call pays nothing.
        before = ATTACKER.balance;
        vm.prank(ATTACKER);
        STAKING.redeem(ids);
        assertEq(ATTACKER.balance, before, "nothing left to claim");

        // A repeated id is rejected (preview and redeem share the check).
        uint256[] memory dup = new uint256[](2);
        dup[0] = 51;
        dup[1] = 51;
        vm.expectRevert(bytes("Duplicate xLoot"));
        STAKING.claimableOf(ATTACKER, dup);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Duplicate xLoot"));
        STAKING.redeem(dup);
    }
}
