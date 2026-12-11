// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ABONDToken.transferFrom writes
// the debited State to userStates[from] instead of userStates[msg.sender], as the Sherlock
// report recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
// `Account` is renamed on import: forge-std's Vm also declares an `Account` type.
import {
    ABONDToken,
    Treasury,
    Account as PocAccount,
    Exploit,
    CUMULATIVE_PRECISION
} from "../patch/src/test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.sol";

// Patch verification for finding 45462 (Autonomint H-9, ABONDToken.transferFrom).
// The control (the attack works on the original code) is the PoC's own test,
// test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45462PatchTest is Test {
    /// Same run, patched token: account2 does not inherit account1's ethBacked, so the
    /// exploit's own check that the State was duplicated fails and nothing is redeemed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 60 ether);
        Treasury treasury = e.treasury();
        PocAccount account2 = e.account2();

        vm.expectRevert(bytes("state not duplicated onto attacker"));
        e.run();

        // The run was rolled back: the attacker got no ETH, the Exploit keeps its 60 ETH.
        assertEq(address(account2).balance, 0, "attacker redeemed nothing");
        assertEq(address(e).balance, 60 ether, "funds returned with the revert");
        assertEq(address(treasury).balance, 0, "treasury untouched");
    }

    /// The same attack steps driven by hand (without the exploit's require), on the patched
    /// token: after transferFrom the spender keeps its own State, and redeeming its full
    /// balance pays exactly the honest 10 ETH, not 20.
    function test_patched_spenderRedeemsOnlyHonestAmount() public {
        ABONDToken abond = new ABONDToken();
        Treasury treasury = new Treasury(abond);
        PocAccount a1 = new PocAccount();
        PocAccount a2 = new PocAccount();
        PocAccount a3 = new PocAccount();
        vm.deal(address(treasury), 50 ether);

        abond.mintWithState(address(a1), 100 ether, 2 ether, CUMULATIVE_PRECISION);
        abond.mintWithState(address(a2), 10 ether, 1 ether, CUMULATIVE_PRECISION);

        a1.approve(abond, address(a2), 1);
        a2.doTransferFrom(abond, address(a1), address(a3), 1);

        (, uint128 eb2, ) = abond.userStates(address(a2));
        assertEq(eb2, 1 ether, "spender keeps its own ethBacked");

        uint256 got = a2.redeem(treasury, uint128(abond.balanceOf(address(a2))));
        assertEq(got, 10 ether, "honest 10 ETH, not 20");
        assertEq(address(a2).balance, 10 ether, "paid");
        assertEq(address(treasury).balance, 40 ether, "treasury lost only the honest amount");
        console2.log("patched redeem (wei)", got);
    }

    /// transferFrom now keeps both ledgers in step: `from`'s State is debited, the receiver
    /// is credited with `from`'s rate, and the spender's State is not touched.
    function test_patched_transferFromDebitsOwner() public {
        ABONDToken abond = new ABONDToken();
        address owner = address(0xA1);
        address spender = address(0xA2);
        address to = address(0xA3);

        abond.mintWithState(owner, 100 ether, 2 ether, CUMULATIVE_PRECISION);
        abond.mintWithState(spender, 10 ether, 1 ether, CUMULATIVE_PRECISION);

        vm.prank(owner);
        abond.approve(spender, 30 ether);
        vm.prank(spender);
        assertTrue(abond.transferFrom(owner, to, 30 ether));

        (uint128 ownerBal, uint128 ownerEb, ) = abond.userStates(owner);
        (uint128 spenderBal, uint128 spenderEb, ) = abond.userStates(spender);
        (uint128 toBal, uint128 toEb, ) = abond.userStates(to);

        assertEq(ownerBal, 70 ether, "owner State debited");
        assertEq(ownerEb, 2 ether, "owner rate unchanged");
        assertEq(spenderBal, 10 ether, "spender State untouched");
        assertEq(spenderEb, 1 ether, "spender rate untouched");
        assertEq(toBal, 30 ether, "receiver credited");
        assertEq(toEb, 2 ether, "receiver inherits owner's rate");

        // ERC20 side matches the colored State.
        assertEq(abond.balanceOf(owner), 70 ether);
        assertEq(abond.balanceOf(spender), 10 ether);
        assertEq(abond.balanceOf(to), 30 ether);
        assertEq(abond.allowance(owner, spender), 0, "allowance spent");
    }
}
