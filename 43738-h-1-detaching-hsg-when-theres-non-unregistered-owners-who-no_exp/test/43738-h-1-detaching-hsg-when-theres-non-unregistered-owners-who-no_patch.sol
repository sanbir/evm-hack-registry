// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HatsSignerGate.detachHSG()
// unregisters Safe owners who no longer wear the signer hat before the gate is
// removed as guard and module, the mitigation Sherlock H-1 recommended. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack
// it runs. HatsSignerGateFixed is left as the original control contract.
import {
    Exploit,
    MockToken,
    MockHats,
    MiniSafe,
    HatsSignerGate,
    Former,
    ISafe
} from "../patch/src/test/43738-h-1-detaching-hsg-when-theres-non-unregistered-owners-who-no.sol";

// Patch verification for finding 43738 (detachHSG leaves a former hat wearer as a Safe owner).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43738-h-1-detaching-hsg-when-theres-non-unregistered-owners-who-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43738PatchTest is Test {
    /// Same attack, patched gate: detachHSG unregisters the former wearer, so the
    /// exploit's `require(safe.isOwner(former), "detach removed the former owner")`
    /// reverts and the run is rolled back. The Safe keeps its 1000 tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        MiniSafe safe = e.safe();
        Former former = e.former();

        vm.expectRevert(bytes("detach removed the former owner"));
        e.run();

        assertEq(token.balanceOf(address(former)), 0, "former received nothing");
        assertEq(token.balanceOf(address(safe)), 1000 ether, "safe keeps 1000");
        assertTrue(safe.isOwner(address(former)), "rollback: former still owner");
        assertEq(safe.guard(), address(e.hsg()), "rollback: gate still attached");
        emit log_named_uint("patched_former_balance", token.balanceOf(address(former)));
        emit log_named_uint("patched_safe_balance", token.balanceOf(address(safe)));
    }

    /// The attack's steps without the exploit's assertions: detach unregisters the
    /// former wearer, pull reverts with Safe: not owner, and the 1000 stay in the Safe.
    function test_patched_formerOwnerCannotPullAfterDetach() public {
        MockToken token = new MockToken();
        MockHats hats = new MockHats();
        MiniSafe safe = new MiniSafe();
        HatsSignerGate hsg = new HatsSignerGate(hats, ISafe(address(safe)), 1, 2);
        Former former = new Former(safe, token);
        safe.attach(address(hsg));
        safe.addOwner(address(former));
        hats.mint(address(this), 1);
        hats.mint(address(former), 2);
        token.mint(address(safe), 1000 ether);

        hats.move(address(former), address(0x2222), 2);
        hsg.detachHSG();

        assertFalse(safe.isOwner(address(former)), "former unregistered");
        assertEq(safe.guard(), address(0), "gate detached as guard");
        assertEq(safe.module(), address(0), "gate detached as module");
        vm.expectRevert(bytes("Safe: not owner"));
        former.pull();
        assertEq(token.balanceOf(address(safe)), 1000 ether, "1000 stayed in the safe");
        assertEq(token.balanceOf(address(former)), 0, "former received nothing");
    }

    /// Honest detach: an owner who still wears the signer hat stays on the Safe,
    /// the gate is removed, and that owner can still move the Safe's tokens.
    function test_patched_detachKeepsHatWearerAndSafeStillPays() public {
        MockToken token = new MockToken();
        MockHats hats = new MockHats();
        MiniSafe safe = new MiniSafe();
        HatsSignerGate hsg = new HatsSignerGate(hats, ISafe(address(safe)), 1, 2);
        address wearer = address(0x3333);
        safe.attach(address(hsg));
        safe.addOwner(wearer);
        hats.mint(address(this), 1);
        hats.mint(wearer, 2);
        token.mint(address(safe), 1000 ether);

        hsg.detachHSG();

        assertTrue(safe.isOwner(wearer), "hat wearer kept the seat");
        assertEq(safe.guard(), address(0), "gate detached as guard");
        assertEq(safe.module(), address(0), "gate detached as module");

        vm.prank(wearer);
        safe.execTransaction(
            address(token), abi.encodeWithSelector(token.transfer.selector, wearer, 1000 ether)
        );
        assertEq(token.balanceOf(wearer), 1000 ether, "wearer received 1000");
        assertEq(token.balanceOf(address(safe)), 0, "safe paid out");
    }
}
