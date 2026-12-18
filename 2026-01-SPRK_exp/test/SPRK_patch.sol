// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {SPRKDrain} from "./2026-01-SPRK.sol";

// Patch verification for the Sparkle! (SPRK) self-transfer inflation.
//
// The fix (patch/fix.diff): transfer(), transferFrom() and mintSparkle() write
// _tobinsClaimed for the first account right after realizing its balance, before
// balanceOf() is read for the second account. With from == to the second read then
// finds no unclaimed Tobin share, so the share is credited once instead of twice.
// patch/runtime/<address>.hex is the patched source (patch/src/Sparkle.sol) compiled
// with the on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-01-SPRK_exp --match-path test/SPRK_patch.sol -vv

interface ISparkle {
    function balanceOf(address) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 value) external returns (bool);
    function sellSparkle(uint256 amount) external returns (bool);
    function mintSparkle() external payable returns (bool);
    function totalSupply() external view returns (uint256);
    function tobinsCollected() external view returns (uint256);
}

ISparkle constant SPRK = ISparkle(0x286ae10228C274a9396a05A56B9E3B8f42D1cE14);

contract SPRKPatchTest is Test {
    // Attack block (Dec 27 2025) minus one, as in test/SPRK_exp.sol
    uint256 constant BLOCK_NUM = 24_101_439 - 1;
    uint256 constant SEED = 20 ether; // the Playground's fundAttackerWei; the attack mints with 5 ETH
    string constant PATCHED_RUNTIME = "patch/runtime/0x286ae10228c274a9396a05a56b9e3b8f42d1ce14.hex";

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", BLOCK_NUM);
        vm.label(address(SPRK), "Sparkle");
    }

    function _applyPatch() internal {
        vm.etch(address(SPRK), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The exploit contract the Playground runs (test/2026-01-SPRK.sol), funded like the Playground.
    function _attack() internal returns (SPRKDrain attacker, uint256 reserveBefore) {
        reserveBefore = address(SPRK).balance;
        attacker = new SPRKDrain();
        vm.deal(address(attacker), SEED);
        attacker.testExploit();
    }

    /// Control: the unpatched token pays out the reserve for self-transfer-inflated SPRK.
    function test_vulnerable_selfTransferDrainsReserve() public {
        (SPRKDrain attacker, uint256 reserveBefore) = _attack();
        emit log_named_decimal_int("vulnerable: attacker ETH profit", int256(address(attacker).balance) - int256(SEED), 18);
        emit log_named_decimal_uint("vulnerable: reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: reserve after", address(SPRK).balance, 18);
        assertGt(address(attacker).balance, SEED + 4 ether, "vulnerable Sparkle pays > 4 ETH profit");
        assertLt(address(SPRK).balance, 1 ether, "reserve drained below 1 ETH");
    }

    /// The same attack against the patched token: the loop only burns tax, selling returns less than minted.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (SPRKDrain attacker, uint256 reserveBefore) = _attack();
        int256 profit = int256(address(attacker).balance) - int256(SEED);
        emit log_named_decimal_int("patched: attacker ETH profit", profit, 18);
        emit log_named_decimal_uint("patched: reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("patched: reserve after", address(SPRK).balance, 18);
        assertLt(profit, 0, "attacker must not profit");
        // The reserve keeps the 5 ETH minted minus only what the shrunken balance redeems.
        assertGt(address(SPRK).balance, reserveBefore, "reserve must not be drained");
    }

    /// A self-transfer on the patched token costs the 2% tax and never raises the balance.
    function test_patched_selfTransferCannotInflate() public {
        _applyPatch();
        vm.deal(alice, 5 ether);
        vm.startPrank(alice);
        SPRK.mintSparkle{value: 5 ether}();
        for (uint256 i; i < 10; i++) {
            uint256 before = SPRK.balanceOf(alice);
            SPRK.transfer(alice, (before * 100) / 102);
            assertLe(SPRK.balanceOf(alice), before, "self-transfer must not inflate");
            before = SPRK.balanceOf(alice);
            SPRK.transfer(alice, 0);
            assertLe(SPRK.balanceOf(alice), before, "zero self-transfer must not inflate");
        }
        // The same through transferFrom (from == to)
        SPRK.approve(alice, type(uint256).max);
        uint256 b = SPRK.balanceOf(alice);
        SPRK.transferFrom(alice, alice, (b * 100) / 102);
        assertLe(SPRK.balanceOf(alice), b, "self-transferFrom must not inflate");
        vm.stopPrank();
    }

    /// Honest flows between distinct accounts give exactly the same balances as the original code.
    function test_patched_transfersBetweenAccountsUnchanged() public {
        uint256[5] memory orig = _honestFlow();
        // Run the identical flow on a fresh fork with the patch applied.
        vm.createSelectFork("http://127.0.0.1:8545", BLOCK_NUM);
        _applyPatch();
        uint256[5] memory pat = _honestFlow();
        for (uint256 i; i < 5; i++) {
            assertEq(pat[i], orig[i], "patched result differs from original for distinct accounts");
        }
        emit log_named_decimal_uint("alice SPRK after mint/transfer/sell", pat[0], 18);
        emit log_named_decimal_uint("bob SPRK after transfer/transferFrom", pat[1], 18);
        emit log_named_decimal_uint("carol SPRK after transferFrom", pat[2], 18);
        emit log_named_decimal_uint("alice ETH after selling", pat[3], 18);
        assertGt(pat[3], 0, "selling paid ETH");
    }

    function _honestFlow() internal returns (uint256[5] memory r) {
        vm.deal(alice, 2 ether);
        vm.deal(bob, 1 ether);
        vm.prank(alice);
        SPRK.mintSparkle{value: 2 ether}();
        vm.prank(bob);
        SPRK.mintSparkle{value: 1 ether}();

        vm.prank(alice);
        SPRK.transfer(bob, 1_000 ether);
        vm.prank(bob);
        SPRK.approve(alice, 500 ether);
        vm.prank(alice);
        SPRK.transferFrom(bob, carol, 500 ether);

        vm.prank(alice);
        SPRK.sellSparkle(5_000 ether);

        r[0] = SPRK.balanceOf(alice);
        r[1] = SPRK.balanceOf(bob);
        r[2] = SPRK.balanceOf(carol);
        r[3] = alice.balance;
        r[4] = SPRK.tobinsCollected();
    }
}
