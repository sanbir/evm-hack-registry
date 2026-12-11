// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TradingStorage.updateGToken
// revokes the old gToken's allowance and approves the new gToken for type(uint256).max
// before storing it, as Gains Network's deployed TradingStorageUtils.updateGToken does.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres.sol";

// Patch verification for finding 37793 (updateGToken never approves the new gToken).
// The control (the new gToken cannot pull on the original code) is the PoC's own test,
// test/37793-h-04-collateral-not-approved-after-updating-of-gtoken-addres_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37793PatchTest is Test {
    uint256 internal constant AMOUNT = 1000e6;

    /// Same run, patched TradingStorage: the new gToken is approved during updateGToken,
    /// so its pull succeeds and the exploit's check that the pull reverted fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        TradingStorage store = e.store();
        GToken oldG = e.oldG();
        GToken freshG = e.freshG();

        vm.expectRevert(bytes("new gToken pulled"));
        e.run();

        // The run was rolled back as a whole: nothing moved, the pointer is the old gToken.
        assertEq(token.balanceOf(address(store)), AMOUNT, "rolled back: diamond balance");
        assertEq(store.gTokens(1), address(oldG), "rolled back: pointer");

        // The same steps outside the reverting run: after the rotation the new gToken is
        // approved and can move the 1,000 USDC, so the collateral is no longer stuck.
        store.updateGToken(address(token), address(freshG));
        assertEq(store.gTokens(1), address(freshG), "pointer updated");
        assertEq(token.allowance(address(store), address(freshG)), type(uint256).max, "new gToken approved");
        freshG.pull(address(store), AMOUNT);
        assertEq(token.balanceOf(address(freshG)), AMOUNT, "new gToken pulled the collateral");
        assertEq(token.balanceOf(address(store)), 0, "nothing stuck in the diamond");
        console2.log("new gToken balance after pull");
        console2.log(token.balanceOf(address(freshG)));
    }

    /// The patched updateGToken still validates its inputs, moves the allowance from the
    /// old gToken to the new one (the old one can no longer pull) and leaves staking alone.
    function test_patched_rotationMovesAllowance() public {
        MockToken token = new MockToken();
        GToken oldG = new GToken(token);
        GToken newG = new GToken(token);
        address staking = address(0xBEEF);
        TradingStorage store = new TradingStorage(token, staking);
        token.mint(address(store), AMOUNT);

        // Unknown collateral and zero gToken are still rejected.
        vm.expectRevert(bytes("DoesntExist"));
        store.updateGToken(address(token), address(newG));

        store.addCollateral(address(token), address(oldG));
        assertEq(token.allowance(address(store), address(oldG)), type(uint256).max, "old approved on add");

        vm.expectRevert(bytes("ZeroAddress"));
        store.updateGToken(address(token), address(0));

        // The old gToken can pull before the rotation.
        oldG.pull(address(store), 100e6);
        assertEq(token.balanceOf(address(oldG)), 100e6, "old pulled before rotation");

        store.updateGToken(address(token), address(newG));
        assertEq(token.allowance(address(store), address(oldG)), 0, "old gToken revoked");
        assertEq(token.allowance(address(store), address(newG)), type(uint256).max, "new gToken approved");
        assertEq(token.allowance(address(store), staking), type(uint256).max, "staking untouched");

        vm.expectRevert(bytes("allowance"));
        oldG.pull(address(store), 1);

        newG.pull(address(store), 900e6);
        assertEq(token.balanceOf(address(newG)), 900e6, "new gToken pulled the rest");
        assertEq(token.balanceOf(address(store)), 0, "diamond emptied by the new gToken");
    }
}
