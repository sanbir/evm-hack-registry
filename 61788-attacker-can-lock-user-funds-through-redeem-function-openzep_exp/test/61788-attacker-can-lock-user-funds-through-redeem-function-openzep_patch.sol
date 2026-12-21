// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FxPoolVulnerable
// uses the iterative _getRootNodeAndCompress from f(x) Protocol PR #22.
// Everything else is byte-for-byte the original file, including Exploit.
import "../patch/src/test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep.sol";

// Patch verification for finding 61788 (recursive root finder locks positions).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61788-attacker-can-lock-user-funds-through-redeem-function-openzep_exp.sol.
//
// Run offline: forge test --offline -vv
contract LockUserFundsViaRedeemPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant CHAIN_DEPTH = 800;
    uint256 internal constant BLOCK_GAS_LIMIT = 30_000_000;
    uint256 internal constant VICTIM_POSITION = 1;
    uint96 internal constant VICTIM_COLL = 100 ether;
    uint96 internal constant VICTIM_DEBT = 40 ether;

    /// Same attack, patched pool: operate() on the depth-800 chain succeeds, so
    /// the exploit's require that the recursive finder reverted fails and the
    /// run is rolled back. The sink never receives the 100e18 lock marker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("expected buggy operate() to revert (funds locked)"));
        e.run();

        assertEq(e.lockedCollateral(), 0, "no locked-collateral marker recorded");
        assertEq(e.sinkMarkerBalance(), 0, "sink marker unset");
        assertEq(e.vulnerableAddr(), address(0), "run rolled back before storing addrs");
    }

    /// Honest close/update still works: a shallow chain and the same depth-800
    /// chain the attacker builds both resolve to the true root under 30M gas,
    /// and the position's collateral and debt stay 100e18 / 40e18 (ratios 1.0).
    function test_patched_operateResolvesDeepAndShallowChains() public {
        FxPoolVulnerable pool = new FxPoolVulnerable();

        pool.seedChain(20, VICTIM_POSITION, VICTIM_COLL, VICTIM_DEBT);
        uint256 shallowRoot = pool.operate{gas: BLOCK_GAS_LIMIT}(VICTIM_POSITION);
        assertEq(shallowRoot, 20, "shallow chain resolves");
        (uint32 nodeId, uint96 colls, uint96 debts) = pool.positionData(VICTIM_POSITION);
        assertEq(nodeId, 20, "shallow position moved to root");
        assertEq(colls, VICTIM_COLL, "shallow colls unchanged at ratio 1.0");
        assertEq(debts, VICTIM_DEBT, "shallow debts unchanged at ratio 1.0");

        pool.seedChain(CHAIN_DEPTH, VICTIM_POSITION, VICTIM_COLL, VICTIM_DEBT);
        uint256 gasBefore = gasleft();
        uint256 deepRoot = pool.operate{gas: BLOCK_GAS_LIMIT}(VICTIM_POSITION);
        uint256 gasUsed = gasBefore - gasleft();
        assertEq(deepRoot, CHAIN_DEPTH, "deep chain resolves to true root");
        (nodeId, colls, debts) = pool.positionData(VICTIM_POSITION);
        assertEq(nodeId, uint32(CHAIN_DEPTH), "deep position moved to root");
        assertEq(colls, VICTIM_COLL, "deep colls unchanged at ratio 1.0");
        assertEq(debts, VICTIM_DEBT, "deep debts unchanged at ratio 1.0");
        assertLt(gasUsed, BLOCK_GAS_LIMIT, "deep operate fits in the 30M block budget");
        console2.log("deep operate gas", gasUsed);
    }
}
