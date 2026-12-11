// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    RoyalRoyaltiesAttacker,
    IRoyal1155LDA,
    IRoyalties,
    USDC_TOKEN,
    ROYAL_LDA_PROXY,
    ROYALTIES_PROXY,
    TIER_ID,
    ZERO_AMOUNT_TRANSFERS,
    TRACE_LDA_TOKEN_NUMBER
} from "./RoyalRoyalties_exp.sol";

// Patch verification for the RoyalRoyalties (June 2026) exploit.
//
// The fix (patch/fix.diff): Royal1155LDA._beforeTokenTransfer() skips a batch item whose
// amounts[i] is 0, the same way it already skips a self-transfer, so an item that moves no
// token no longer adds 1 to the receiver's per-tier balance (tierBalanceOf).
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the Royal1155LDA implementation behind the proxy.
//
// Run offline: _shared/run_poc.sh 2026-06-RoyalRoyalties_exp --match-path test/RoyalRoyalties_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface ILdaAdmin {
    function owner() external view returns (address);
    function createTier(uint128 tierId, uint256 maxSupply) external;
    function mintLDAToOwner(address recipient, uint256 ldaId, bytes calldata data) external;
    function tierExists(uint128 tierId) external view returns (bool);
    function tierBalanceOf(uint128 tierId, address owner) external view returns (uint256);
    function balanceOf(address account, uint256 id) external view returns (uint256);
    function ownerOf(uint256 ldaId) external view returns (address);
    function safeTransferFrom(address from, address to, uint256 id, uint256 amount, bytes calldata data) external;
    function safeBatchTransferFrom(
        address from,
        address to,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external;
}

interface IRoyaltiesAdmin {
    function owner() external view returns (address);
    function initializeTier(uint128 tierId, address reclaimer) external;
}

contract RoyalRoyaltiesPatchTest is Test {
    address constant LDA_IMPL = 0xD5b297C08D890376B6cbdBA6023a39FFBDf65C78;
    string constant PATCHED_RUNTIME = "patch/runtime/0xd5b297c08d890376b6cbdba6023a39ffbdf65c78.hex";

    ILdaAdmin constant LDA = ILdaAdmin(ROYAL_LDA_PROXY);
    IERC20Min constant USDC = IERC20Min(USDC_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8549", 89_018_050);
        vm.label(USDC_TOKEN, "USDC");
        vm.label(ROYAL_LDA_PROXY, "Royal1155LDA Proxy");
        vm.label(LDA_IMPL, "Royal1155LDA (implementation)");
        vm.label(ROYALTIES_PROXY, "Royalties Proxy");
    }

    function _applyPatch() internal {
        vm.etch(LDA_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already has code at this test's CREATE addresses, so deploy the PoC's
    /// attack contract with CREATE2 and a fixed salt.
    function _deployAttacker() internal returns (RoyalRoyaltiesAttacker) {
        return new RoyalRoyaltiesAttacker{salt: bytes32(uint256(0x526f79616c))}();
    }

    function _zeroAmountBatch(address from, address to, uint256 n) internal {
        uint256[] memory ids = new uint256[](n);
        uint256[] memory amounts = new uint256[](n);
        uint256 ldaId = (uint256(TIER_ID) << 128) | TRACE_LDA_TOKEN_NUMBER;
        for (uint256 i; i < n; ++i) {
            ids[i] = ldaId;
        }
        vm.prank(from);
        LDA.safeBatchTransferFrom(from, to, ids, amounts, "");
    }

    /// Control: on the original code the same attack drains the Royalties float.
    function test_vulnerable_zeroAmountBatchDrainsRoyalties() public {
        uint256 floatBefore = USDC.balanceOf(ROYALTIES_PROXY);
        RoyalRoyaltiesAttacker attacker = _deployAttacker();
        uint256 profit = attacker.execute();
        uint256 floatAfter = USDC.balanceOf(ROYALTIES_PROXY);

        emit log_named_decimal_uint("vulnerable: attacker profit (USDC)", profit, 6);
        emit log_named_decimal_uint("vulnerable: Royalties float before", floatBefore, 6);
        emit log_named_decimal_uint("vulnerable: Royalties float after", floatAfter, 6);
        assertGt(profit, 260_000e6, "attacker should drain the float");
        assertLt(floatAfter, 1e6, "Royalties float should be emptied");
    }

    /// The patched LDA: the same attack reverts and Royalties keeps all of its USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 floatBefore = USDC.balanceOf(ROYALTIES_PROXY);
        RoyalRoyaltiesAttacker attacker = _deployAttacker();

        // The exploit asserts tierBalanceOf(receiver) == 100 after its batch; it is 0 now.
        vm.expectRevert(stdError.assertionError);
        attacker.execute();

        emit log_named_decimal_uint("patched: Royalties float before", floatBefore, 6);
        emit log_named_decimal_uint("patched: Royalties float after", USDC.balanceOf(ROYALTIES_PROXY), 6);
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(address(attacker)), 6);
        assertEq(USDC.balanceOf(ROYALTIES_PROXY), floatBefore, "Royalties float must be untouched");
        assertEq(USDC.balanceOf(address(attacker)), 0, "attacker gains nothing");
    }

    /// The root cause directly: 100 zero-amount items no longer inflate tierBalanceOf
    /// (vulnerable: 0 -> 100; patched: stays 0).
    function test_patched_zeroAmountBatchAddsNoTierBalance() public {
        address mallory = makeAddr("mallory");
        address receiverV = makeAddr("receiverVulnerable");
        address receiverP = makeAddr("receiverPatched");

        _zeroAmountBatch(mallory, receiverV, ZERO_AMOUNT_TRANSFERS);
        assertEq(LDA.tierBalanceOf(TIER_ID, receiverV), ZERO_AMOUNT_TRANSFERS, "original code inflates");

        _applyPatch();
        _zeroAmountBatch(mallory, receiverP, ZERO_AMOUNT_TRANSFERS);
        emit log_named_uint("patched: receiver tierBalanceOf(42) after 100 zero items", LDA.tierBalanceOf(TIER_ID, receiverP));
        assertEq(LDA.tierBalanceOf(TIER_ID, receiverP), 0, "zero-amount items must not count");
        assertEq(LDA.tierBalanceOf(TIER_ID, mallory), 0);
    }

    /// Honest flow on the patched code: mint a 2-LDA tier, pay royalties pro-rata, transfer an
    /// LDA (single and batch with a zero-amount item mixed in) and pay again.
    function test_patched_royaltiesStillPaidProRataAfterTransfers() public {
        _applyPatch();
        uint128 tier = 0xC0FFEE;
        assertFalse(LDA.tierExists(tier));

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");
        address dave = makeAddr("dave");
        uint256 id1 = (uint256(tier) << 128) | 1;
        uint256 id2 = (uint256(tier) << 128) | 2;

        vm.startPrank(LDA.owner());
        LDA.createTier(tier, 2);
        LDA.mintLDAToOwner(alice, id1, "");
        LDA.mintLDAToOwner(bob, id2, "");
        vm.stopPrank();
        vm.prank(IRoyaltiesAdmin(ROYALTIES_PROXY).owner());
        IRoyaltiesAdmin(ROYALTIES_PROXY).initializeTier(tier, dave);
        assertEq(LDA.tierBalanceOf(tier, alice), 1);
        assertEq(LDA.tierBalanceOf(tier, bob), 1);

        // Give the depositor 2,000 USDC (taken from the QuickSwap pair, which holds plenty).
        vm.prank(0x6e7a5FAFcec6BB1e78bAE2A1F0B612012BF14827);
        USDC.transfer(dave, 2_000e6);

        _deposit(dave, tier, 1_000e6);
        assertEq(_claim(alice, tier), 500e6, "alice gets half of the first deposit");

        // Alice sells her LDA to carol in a batch that also carries a zero-amount item of bob's id.
        uint256[] memory ids = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        ids[0] = id1;
        amounts[0] = 1;
        ids[1] = id2;
        amounts[1] = 0;
        vm.prank(alice);
        LDA.safeBatchTransferFrom(alice, carol, ids, amounts, "");
        assertEq(LDA.tierBalanceOf(tier, alice), 0, "alice's tier balance moves out");
        assertEq(LDA.tierBalanceOf(tier, carol), 1, "carol counts only the real item");
        assertEq(LDA.ownerOf(id1), carol);
        assertEq(LDA.ownerOf(id2), bob, "the zero-amount item does not move ownership");

        // A plain single transfer still works too.
        vm.prank(carol);
        LDA.safeTransferFrom(carol, alice, id1, 1, "");
        vm.prank(alice);
        LDA.safeTransferFrom(alice, carol, id1, 1, "");
        assertEq(LDA.tierBalanceOf(tier, carol), 1);

        _deposit(dave, tier, 1_000e6);
        uint256 carolGot = _claim(carol, tier);
        uint256 bobGot = _claim(bob, tier);
        uint256 aliceGot = _claim(alice, tier);
        emit log_named_decimal_uint("patched: carol claims (2nd deposit)", carolGot, 6);
        emit log_named_decimal_uint("patched: bob claims (both deposits)", bobGot, 6);
        assertEq(carolGot, 500e6, "carol gets half of the second deposit");
        assertEq(bobGot, 1_000e6, "bob gets half of each deposit");
        assertEq(aliceGot, 0, "alice already claimed her share");
    }

    function _deposit(address depositor, uint128 tier, uint256 amount) internal {
        vm.startPrank(depositor);
        USDC.approve(ROYALTIES_PROXY, amount);
        IRoyalties(ROYALTIES_PROXY).deposit(depositor, tier, amount);
        vm.stopPrank();
    }

    function _claim(address who, uint128 tier) internal returns (uint256 paid) {
        uint128[] memory tiers = new uint128[](1);
        tiers[0] = tier;
        uint256 before = USDC.balanceOf(who);
        vm.prank(who);
        IRoyalties(ROYALTIES_PROXY).claim(who, tiers, who);
        paid = USDC.balanceOf(who) - before;
    }
}
