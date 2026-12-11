// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PositionManager.decreaseLiquidity
// first requires the position's pool to hold the vault's own token (stNXM, modelled as
// address(this) in token0), the check EaseDeFi added to stNXM.decreaseLiquidity in commit
// 8071708 ("Dex token ID is not valid."). The Exploit is unchanged.
import "../patch/src/test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.sol";

// Patch verification for finding 64081 (decreaseLiquidity accepts a position from any pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw_exp.sol.
//
// Run offline: forge test --offline -vv
contract PositionPoolCheckPatchTest is Test {
    /// Same attack, patched code: unwinding the arbitrary position 1 reverts, so nothing is
    /// removed and no harm is recorded.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("Dex token ID is not valid."));
        exploit.run();

        // run() reverted as a whole: nothing was taken or recorded.
        assertEq(exploit.stolen(), 0, "nothing removed");
        assertFalse(exploit.harmed(), "harm not recorded");

        // The same call step by step, without the all-or-nothing revert of run():
        PositionManager nfp = new PositionManager();
        assertEq(nfp.token0(1), address(0), "position 1 is not in the stNXM pool");
        vm.expectRevert(bytes("Dex token ID is not valid."));
        nfp.decreaseLiquidity(1, 1000);
        assertEq(nfp.liquidity(1), 1000, "foreign position keeps its liquidity");
        assertEq(nfp.liquidity(2), 1000, "vault position untouched");
    }

    /// The vault's own wNXM/stNXM position can still be unwound, partly and then fully, and the
    /// usual liquidity bound still applies.
    function test_patched_vaultPositionStillDecreases() public {
        PositionManager nfp = new PositionManager();
        assertEq(nfp.token0(2), address(nfp), "position 2 holds stNXM as token0");

        assertEq(nfp.decreaseLiquidity(2, 400), 400, "partial decrease returns the amount");
        assertEq(nfp.liquidity(2), 600, "liquidity reduced by 400");

        vm.expectRevert(bytes("liquidity"));
        nfp.decreaseLiquidity(2, 601);

        assertEq(nfp.decreaseLiquidity(2, 600), 600, "full decrease returns the rest");
        assertEq(nfp.liquidity(2), 0, "position fully unwound");
        assertEq(nfp.liquidity(1), 1000, "foreign position untouched");
    }
}
