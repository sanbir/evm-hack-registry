// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ClaggBaseAdapter.withdraw computes
// the gain as the whole amount once withdrawn has reached deposited, and as
// withdrawn + amount - deposited otherwise, as in the fix Cantina verified for Clave.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s.sol";

// Patch verification for finding 46277 (ClaggBaseAdapter._handleFee underflows once
// withdrawn passes deposited). The control (the second withdraw reverts and 10 tokens stay
// locked on the original code) is the PoC's own test,
// test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46277PatchTest is Test {
    /// Same run, patched adapter: the second withdraw of 10 succeeds, so the run's own check
    /// that it reverted fails and the run is rolled back. Replaying the same calls as the
    /// depositor then shows the last 10 tokens come out: nothing stays locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        ClaggBaseAdapter adapter = e.adapter();
        address sink = e.feeSink();

        vm.expectRevert(bytes("second withdraw did not revert"));
        e.run();

        // The run was rolled back: the depositor still holds its 100, the adapter is empty.
        assertEq(token.balanceOf(address(e)), 100 ether, "rolled back: depositor keeps 100");
        assertEq(token.balanceOf(address(adapter)), 0, "rolled back: adapter empty");
        assertFalse(e.secondReverted(), "flag not set");

        // The same sequence the exploit performs, as the same depositor.
        vm.startPrank(address(e));
        token.approve(address(adapter), 100 ether);
        adapter.deposit(100 ether);
        token.mint(address(adapter), 20 ether);
        adapter.withdraw(110 ether);
        assertEq(token.balanceOf(address(e)), 109 ether, "first withdraw: 110 minus fee 1");
        adapter.withdraw(10 ether); // reverted with an underflow on the original code
        vm.stopPrank();

        assertEq(token.balanceOf(address(adapter)), 0, "nothing locked in the adapter");
        assertEq(token.balanceOf(address(e)), 118 ether, "depositor got 109 + 9");
        assertEq(token.balanceOf(sink), 2 ether, "fee 1 on each 10 of gain");
        (uint256 deposited, uint256 withdrawn) = adapter.users(address(e));
        assertEq(deposited, 100 ether, "deposited");
        assertEq(withdrawn, 120 ether, "withdrawn");
        console2.log("depositor balance after both withdraws");
        console2.log(token.balanceOf(address(e)));
    }

    /// Honest flows through the patched withdraw: no fee while the user is only taking back
    /// principal, a fee only on the part of a withdraw above the principal, and a fee on the
    /// whole amount once the principal has been taken back (not on the lifetime profit again).
    function test_patched_feeChargedOnlyOnGain() public {
        address user = address(0xA11CE);
        address sink = address(0xFEE);
        MiniToken token = new MiniToken();
        ClaggBaseAdapter adapter = new ClaggBaseAdapter(token, sink);
        token.mint(user, 100 ether);

        vm.startPrank(user);
        token.approve(address(adapter), 100 ether);
        adapter.deposit(100 ether);

        // 60 of principal: no gain, no fee.
        adapter.withdraw(60 ether);
        assertEq(token.balanceOf(user), 60 ether, "principal only: no fee");
        assertEq(token.balanceOf(sink), 0, "no fee yet");

        // The position earns 20.
        token.mint(address(adapter), 20 ether);

        // 50 crosses the principal: 40 principal + 10 gain, fee 1.
        adapter.withdraw(50 ether);
        assertEq(token.balanceOf(user), 109 ether, "60 + 49");
        assertEq(token.balanceOf(sink), 1 ether, "fee on 10 of gain");

        // The last 10 is all gain: fee 1 on this 10, not 2 on the lifetime 20.
        adapter.withdraw(10 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(user), 118 ether, "60 + 49 + 9");
        assertEq(token.balanceOf(sink), 2 ether, "10% of the 20 earned");
        assertEq(token.balanceOf(address(adapter)), 0, "adapter empty");
    }

    /// A user who never earns anything pays no fee, including a full withdraw of the principal.
    function test_patched_noProfitNoFee() public {
        address user = address(0xB0B);
        address sink = address(0xFEE);
        MiniToken token = new MiniToken();
        ClaggBaseAdapter adapter = new ClaggBaseAdapter(token, sink);
        token.mint(user, 100 ether);

        vm.startPrank(user);
        token.approve(address(adapter), 100 ether);
        adapter.deposit(100 ether);
        adapter.withdraw(100 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(user), 100 ether, "full principal back");
        assertEq(token.balanceOf(sink), 0, "no fee without gain");
        assertEq(token.balanceOf(address(adapter)), 0, "adapter empty");
    }
}
