// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): before the admin-fee
// addLiquidity, UpliftOnlyExample.onAfterRemoveLiquidity adds 1 wei to each
// maxAmountsIn entry and takes that wei from the LP's hook-adjusted amount out
// (QuantAMM commit c742f09). removeLiquidity pays the hook-adjusted amount from the
// vault, which holds the tokens. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in.sol";

// Patch verification for finding 49682 (admin-fee maxAmountsIn is 1 wei short).
// The control (the removal reverts and 1,000 tokens stay locked on the original code)
// is the PoC's own test,
// test/49682-slight-miscalculation-in-maxamountsin-for-admin-fee-logic-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49682PatchTest is Test {
    address internal constant USER = address(uint160(0xA11CE));
    uint256 internal constant DEPOSIT = 1000 ether;

    /// Same run, patched hook: the admin-fee add fits under the cap, the removal goes
    /// through and the LP is paid, so the exploit's checks that the exit reverted fail.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Vault vault = e.vault();
        UpliftOnlyExample hook = e.hook();

        vm.expectRevert(bytes("removed"));
        e.run();

        // The same calls the run makes, without its checks that the bug fired.
        token.mint(address(vault), DEPOSIT);
        uint256 exitFee = hook.mulDown(4, hook.adminFeePercent());
        uint256 capBeforeBuffer = hook.mulDown(exitFee, hook.adminFeePercent());
        uint256 amountInRaw = (vault.balance() * 2) / vault.totalSupply();
        assertEq(capBeforeBuffer, 1, "mulDown cap is still 1 wei");
        assertEq(amountInRaw, 2, "the vault still wants 2 wei");

        bool removed = hook.removeLiquidity(USER, DEPOSIT);

        assertTrue(removed, "removal completed");
        assertFalse(hook.lastRemoveReverted(), "no AmountInAboveMax");
        assertEq(token.balanceOf(USER), DEPOSIT - 1, "LP paid 1,000 tokens minus the 1 wei buffer");
        assertEq(token.balanceOf(address(vault)), 1, "only the buffer wei stays in the vault");
        assertEq(vault.balance(), 1000 ether + 2, "admin fee redeposited: 2 wei in");
        assertEq(vault.totalSupply(), 1000 ether + 2, "admin fee BPT minted: 2");
        console2.log("LP paid");
        console2.log(token.balanceOf(USER));
        console2.log("left in vault");
        console2.log(token.balanceOf(address(vault)));
    }

    /// The patched hook still charges the admin fee through the proportional add,
    /// returns the amount out minus 1 wei, and a second LP can exit after the first.
    function test_patched_adminFeeAddedAndLpsExit() public {
        Token token = new Token();
        address pool = address(uint160(0xB001));
        address admin = address(uint160(0xAD11));
        Vault vault = new Vault(token, pool, admin);
        UpliftOnlyExample hook = new UpliftOnlyExample(vault, token, pool);
        assertEq(vault.getQuantAMMAdmin(), admin, "admin");

        // The hook callback itself: succeeds and returns the adjusted amount out.
        (bool ok, uint256[] memory adjusted) = hook.onAfterRemoveLiquidity(USER, DEPOSIT);
        assertTrue(ok, "callback ok");
        assertEq(adjusted.length, 1, "one token");
        assertEq(adjusted[0], 1000 ether - 1, "amount out minus the 1 wei buffer");
        assertEq(vault.balance(), 1000 ether + 2, "proportional add took 2 wei");
        assertEq(vault.totalSupply(), 1000 ether + 2, "2 BPT minted for the admin fee");

        // First LP exits.
        token.mint(address(vault), DEPOSIT);
        assertTrue(hook.removeLiquidity(USER, DEPOSIT), "first exit");
        assertEq(token.balanceOf(USER), DEPOSIT - 1, "first LP paid");

        // Second LP exits after more liquidity arrives; the admin fee is charged again.
        address user2 = address(uint160(0xB0B));
        token.mint(address(vault), DEPOSIT);
        assertTrue(hook.removeLiquidity(user2, DEPOSIT), "second exit");
        assertEq(token.balanceOf(user2), DEPOSIT - 1, "second LP paid");
        assertEq(token.balanceOf(address(vault)), 2, "one buffer wei per exit stays in the vault");
        assertFalse(hook.lastRemoveReverted(), "no revert");
        assertEq(vault.totalSupply(), 1000 ether + 6, "admin fee BPT minted on every exit");
    }
}
