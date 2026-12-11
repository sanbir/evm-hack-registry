// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// RewardsDistributor.depositIntoBalancerPool computes its slippage floor from
// balancerPool.getActualSupply() instead of balancerPool.totalSupply().
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the sandwich it runs.
import "../patch/src/test/38187-getactualsupply-should-be-used-instead-of-totalsupply-for-ba.sol";

// Patch verification for finding 38187 (totalSupply() instead of getActualSupply()
// in RewardsDistributor._depositIntoBalancerPool). The control (the sandwiched join
// goes through on the original code) is the PoC's own test,
// test/38187-getactualsupply-should-be-used-instead-of-totalsupply-for-ba_exp.sol.
//
// Run offline: forge test --offline -vv
contract WeakSlippageFloorPatchTest is Test {
    /// Same sandwich, patched distributor: the floor is 210 BPT (from getActualSupply()),
    /// the sandwiched join would give only 204, so the join reverts and the deposit
    /// does not execute at the degraded price.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockBalancerPool pool = e.pool();
        MockBalancerVault vault = e.vault();
        address distributor = address(e.distributor());

        vm.expectRevert(bytes("BAL#208: bptAmountOut below minimum"));
        e.run();

        // No sandwiched join: the depositor got no BPT at the degraded price and
        // the pool is exactly as before (the deposit can be retried unsandwiched).
        assertEq(pool.balanceOf(distributor), 0, "no BPT minted at the sandwiched price");
        assertEq(pool.totalSupply(), 2000, "no BPT minted");
        (uint256 r0, uint256 r1) = vault.getPoolTokens();
        assertEq(r0, 1000, "WETH reserve unchanged");
        assertEq(r1, 1000, "ALCX reserve unchanged");
        assertFalse(vault.sandwiched(), "front-run rolled back too");
    }

    /// An honest, unsandwiched deposit through the patched distributor still works
    /// and receives the full fair 210 BPT (floor 210 == fair output 210).
    function test_patched_honestDepositGetsFairBpt() public {
        MockBalancerPool pool = new MockBalancerPool(2000, 100);
        MockBalancerVault vault = new MockBalancerVault(IMockBalancerPool(address(pool)), 1000, 1000);
        pool.setVault(address(vault));
        RewardsDistributor distributor = new RewardsDistributor(vault, IMockBalancerPool(address(pool)));

        uint256 received = distributor.depositIntoBalancerPool(100, 100);

        assertEq(received, 210, "fair BPT for 100 WETH + 100 ALCX at the true supply 2100");
        assertEq(pool.balanceOf(address(distributor)), 210, "BPT minted to the depositor");
        (uint256 r0, uint256 r1) = vault.getPoolTokens();
        assertEq(r0, 1100, "WETH deposited");
        assertEq(r1, 1100, "ALCX deposited");
    }

    /// With no pending protocol fees the two supplies agree, so the patched floor equals
    /// the old one: the fix changes nothing for a pool without unminted fees.
    function test_patched_noPendingFeesSameAsBefore() public {
        MockBalancerPool pool = new MockBalancerPool(2000, 0);
        MockBalancerVault vault = new MockBalancerVault(IMockBalancerPool(address(pool)), 1000, 1000);
        pool.setVault(address(vault));
        RewardsDistributor distributor = new RewardsDistributor(vault, IMockBalancerPool(address(pool)));

        assertEq(distributor.depositIntoBalancerPool(100, 100), 200, "fair BPT at supply 2000");
    }
}
