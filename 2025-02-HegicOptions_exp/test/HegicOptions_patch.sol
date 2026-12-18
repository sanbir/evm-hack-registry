// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Hegic WBTC ATM Puts pool (Feb 2025) re-withdrawable tranche.
//
// The fix (patch/fix.diff): `_withdraw()` in HegicPool.sol (base of HegicPUT) has its
// `require(t.state == TrancheState.Open);` uncommented, as in Hegic's own V8888 pool. A tranche
// that was already withdrawn is Closed, so withdrawing it again reverts. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the on-chain
// contract's exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-02-HegicOptions_exp --match-path test/HegicOptions_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IHegicPUT {
    function withdrawWithoutHedge(uint256 trancheID) external returns (uint256 amount);
    function withdraw(uint256 trancheID) external returns (uint256 amount);
    function provideFrom(address account, uint256 amount, bool hedged, uint256 minShare)
        external
        returns (uint256 share);
    function tranches(uint256 id)
        external
        view
        returns (uint8 state, uint256 share, uint256 amount, uint256 creationTimestamp);
    function totalShare() external view returns (uint256);
    function totalBalance() external view returns (uint256);
    function lockupPeriod() external view returns (uint256);
    function ownerOf(uint256 id) external view returns (address);
}

contract HegicOptionsPatchTest is Test {
    IHegicPUT constant POOL = IHegicPUT(0x7094E706E75E13D1E0ea237f71A7C4511e9d270B);
    IERC20Like constant WBTC = IERC20Like(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    address constant ATTACKER = 0xF51E888616a123875EAf7AFd4417fbc4111750f7; // owns tranche #2
    // anvil_state.json holds one snapshot (the state before Attack Tx 1, block 21,912,408) and
    // anvil serves it at its head block 21,912,423 with no historical states, so the fork is
    // pinned to the head (forking at 21,912,408 fails with BlockOutOfRangeError).
    uint256 constant FORK_BLOCK = 21_912_423;
    uint256 constant CALLS = 100; // Tx1: 100 x withdrawWithoutHedge(2)
    uint8 constant CLOSED = 2; // TrancheState { Invalid, Open, Closed }
    string constant PATCHED_RUNTIME = "patch/runtime/0x7094e706e75e13d1e0ea237f71a7c4511e9d270b.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(POOL), "HegicPUT");
        vm.label(address(WBTC), "WBTC");
        vm.label(ATTACKER, "AttackContract");
    }

    function _applyPatch() internal {
        vm.etch(address(POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original pool pays tranche #2 out 100 more times (same calls as the PoC's Tx1).
    function test_vulnerable_closedTrancheDrainsPool() public {
        (uint8 state,,,) = POOL.tranches(2);
        assertEq(state, CLOSED, "tranche #2 is already closed at the fork block");
        uint256 attackerBefore = WBTC.balanceOf(ATTACKER);
        uint256 poolBefore = WBTC.balanceOf(address(POOL));

        vm.startPrank(ATTACKER, ATTACKER);
        for (uint256 i = 0; i < CALLS; i++) {
            POOL.withdrawWithoutHedge(2);
        }
        vm.stopPrank();

        uint256 gained = WBTC.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker gained WBTC", gained, 8);
        emit log_named_decimal_uint("vulnerable: pool lost WBTC", poolBefore - WBTC.balanceOf(address(POOL)), 8);
        assertEq(gained, 25_000_000, "100 x 0.0025 WBTC paid out of a closed tranche");
    }

    /// The patched pool: the same 100 calls all revert and nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = WBTC.balanceOf(ATTACKER);
        uint256 poolBefore = WBTC.balanceOf(address(POOL));
        uint256 shareBefore = POOL.totalShare();
        uint256 balanceBefore = POOL.totalBalance();

        vm.startPrank(ATTACKER, ATTACKER);
        for (uint256 i = 0; i < CALLS; i++) {
            vm.expectRevert(bytes("")); // bare require(t.state == TrancheState.Open)
            POOL.withdrawWithoutHedge(2);
        }
        vm.expectRevert(bytes(""));
        POOL.withdraw(2); // the other entry into _withdraw() is closed too
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker gained WBTC", WBTC.balanceOf(ATTACKER) - attackerBefore, 8);
        emit log_named_decimal_uint("patched: pool WBTC balance", WBTC.balanceOf(address(POOL)), 8);
        assertEq(WBTC.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(WBTC.balanceOf(address(POOL)), poolBefore, "pool keeps its WBTC");
        assertEq(POOL.totalShare(), shareBefore, "totalShare unchanged");
        assertEq(POOL.totalBalance(), balanceBefore, "totalBalance unchanged");
    }

    /// The patch keeps LP withdrawals working: an honest LP deposits, waits out the lockup and
    /// withdraws its full deposit once; a second withdrawal of the same tranche reverts.
    function test_patched_honestLpWithdrawsOnce() public {
        _applyPatch();
        // The sparse fork dump never read maxDepositAmount (slot 13); its real value is the
        // source's initializer type(uint256).max (eth_getStorageAt on mainnet returns 2^256-1).
        vm.store(address(POOL), bytes32(uint256(13)), bytes32(type(uint256).max));

        address lp = makeAddr("lp");
        uint256 deposit = 10_000_000; // 0.1 WBTC
        deal(address(WBTC), lp, deposit);

        vm.startPrank(lp, lp);
        WBTC.approve(address(POOL), deposit);
        POOL.provideFrom(lp, deposit, false, 0);
        vm.stopPrank();
        uint256 id = 3; // tranches.length was 3 at the fork block
        assertEq(POOL.ownerOf(id), lp, "LP owns the new tranche");
        (uint8 state,,,) = POOL.tranches(id);
        assertEq(state, 1, "new tranche is Open");

        vm.warp(block.timestamp + POOL.lockupPeriod() + 1);
        vm.prank(lp, lp);
        uint256 got = POOL.withdrawWithoutHedge(id);
        emit log_named_decimal_uint("patched: LP withdrew WBTC", got, 8);
        assertApproxEqAbs(got, deposit, 1, "LP gets its deposit back");
        assertEq(WBTC.balanceOf(lp), got, "WBTC transferred to the LP");
        (state,,,) = POOL.tranches(id);
        assertEq(state, CLOSED, "tranche closed after withdrawal");

        vm.prank(lp, lp);
        vm.expectRevert(bytes(""));
        POOL.withdrawWithoutHedge(id);
        assertEq(WBTC.balanceOf(lp), got, "no second payout");
    }
}
