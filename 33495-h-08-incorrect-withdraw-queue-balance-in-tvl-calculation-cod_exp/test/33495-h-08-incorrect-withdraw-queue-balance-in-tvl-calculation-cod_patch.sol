// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RestakeManager.calculateTVLs
// prices the withdraw-queue balance of collateralTokens[j] with collateralTokens[j]'s
// oracle price, the fix Renzo shipped (PR #87, commit 2e4f4c6). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.sol";

// Patch verification for finding 33495 (Renzo H-08, wrong loop index in the
// withdraw-queue TVL). The control (the attack succeeds on the original code) is the
// PoC's own test, test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod_exp.sol.
//
// Run offline: forge test --offline -vv
contract RenzoWrongIndexTvlPatchTest is Test {
    address internal constant WQ = address(0xBEEF);

    /// Same run, patched manager: calculateTVLs values the withdraw queue at $111, equal
    /// to the correct TVL, so the run's check that TVL is understated reverts and no
    /// shares are minted. The same two deposits then mint only the fair share count.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RestakeManager manager = e.manager();
        MockERC20 token0 = e.token0();

        vm.expectRevert(bytes("TVL not understated"));
        e.run();

        // The run was rolled back: no shares exist, the attacker kept its 10 token0.
        assertEq(manager.totalSupply(), 0, "no shares minted");
        assertEq(manager.balanceOf(address(e)), 0, "attacker holds no shares");
        assertEq(token0.balanceOf(address(e)), 10e18, "attacker token0 untouched");

        // The patched TVL equals the correct one: the OD (the Exploit, deployer of the
        // manager) holds 10 token0 = $10, the queue 1*$1 + 1*$10 + 1*$100 = $111.
        assertEq(manager.calculateTVLs(), 121e18, "patched TVL");
        assertEq(manager.calculateTVLs(), manager.calculateTVLsCorrect(), "no understatement");

        // The exploit's two deposits, replayed by this contract on the same state.
        token0.mint(address(this), 2e18);
        uint256 seed = manager.deposit(token0, 1e18);
        assertEq(seed, 1e18, "seed deposit 1:1");
        // The second deposit is priced against the full TVL ($122 after the seed).
        uint256 tvlBefore = manager.calculateTVLsCorrect();
        assertEq(manager.calculateTVLs(), tvlBefore, "still no understatement");
        uint256 second = manager.deposit(token0, 1e18);
        uint256 fair = uint256(1e18 * 1e18) / tvlBefore;
        assertEq(second, fair, "second deposit mints only the fair share");
        // The vulnerable run minted 1e18 * 1e18 / 13e18 against its understated $13 TVL.
        assertLt(second, uint256(1e18 * 1e18) / 13e18, "far below the vulnerable mint");
        console2.log("patched second-deposit shares", second);
    }

    /// The patched TVL values every collateral token at its own price, both in the
    /// withdraw queue and at the operator delegator, and deposits price against it.
    function test_patched_tvlCountsEveryCollateral() public {
        RenzoOracle oracle = new RenzoOracle();
        MockERC20 t0 = new MockERC20();
        MockERC20 t1 = new MockERC20();
        MockERC20 t2 = new MockERC20();
        RestakeManager m = new RestakeManager(WQ, oracle);
        m.addCollateral(t0);
        m.addCollateral(t1);
        m.addCollateral(t2);
        oracle.setPrice(address(t0), 1e18);
        oracle.setPrice(address(t1), 10e18);
        oracle.setPrice(address(t2), 100e18);

        // Only token2 in the queue: valued at its own $100, not token0's $1.
        t2.mint(WQ, 1e18);
        assertEq(m.calculateTVLs(), 100e18, "token2 priced with its own price");

        t0.mint(WQ, 1e18);
        t1.mint(WQ, 1e18);
        assertEq(m.calculateTVLs(), 111e18, "1 + 10 + 100");
        assertEq(m.calculateTVLs(), m.calculateTVLsCorrect(), "matches reference");

        // A depositor's token1 lands at the OD (this contract) and is counted once, at $10.
        address alice = address(0xA11CE);
        t1.mint(alice, 2e18);
        vm.prank(alice);
        uint256 first = m.deposit(t1, 1e18);
        assertEq(first, 10e18, "empty vault: shares = deposit value");
        assertEq(m.calculateTVLs(), 121e18, "OD token1 $10 + WQ $111");
        vm.prank(alice);
        uint256 second = m.deposit(t1, 1e18);
        assertEq(second, uint256(10e18 * 10e18) / 121e18, "second deposit priced against TVL before it");
        assertEq(m.calculateTVLs(), 131e18, "OD 2 token1 + WQ");
    }
}
