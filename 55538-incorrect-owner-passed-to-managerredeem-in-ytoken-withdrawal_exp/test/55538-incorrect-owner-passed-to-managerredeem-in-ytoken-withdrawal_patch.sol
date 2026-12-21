// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YToken._withdraw
// passes `owner` to Manager.redeem, the argument YieldFi shipped after Cyfrin
// finding 55538. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal.sol";

// Patch verification for finding 55538 (wrong owner passed to Manager.redeem).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55538PatchTest is Test {
    uint256 internal constant VICTIM_SHARES = 100 ether;
    uint256 internal constant U1_SHARES = 50 ether;
    uint256 internal constant REDEEM = 50 ether;

    /// Same attack, patched YToken: the delegated redeem burns the owner's shares,
    /// so the exploit's check that u1's shares fell to 0 reverts and the run is
    /// rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        YToken ytoken = exploit.ytoken();
        address victim = address(exploit.victim());
        address u1 = address(exploit.u1());

        assertEq(ytoken.balanceOf(victim), VICTIM_SHARES, "setup: victim shares");
        assertEq(ytoken.balanceOf(u1), U1_SHARES, "setup: u1 shares");

        vm.expectRevert(bytes("expected u1 shares wrongly burned to 0"));
        exploit.run();

        // The run was rolled back: neither account was debited.
        assertEq(ytoken.balanceOf(victim), VICTIM_SHARES, "victim shares intact after revert");
        assertEq(ytoken.balanceOf(u1), U1_SHARES, "u1 shares intact after revert");
        assertEq(ytoken.allowance(victim, u1), 0, "allowance unset after revert");
        assertEq(ytoken.totalSupply(), VICTIM_SHARES + U1_SHARES, "supply intact after revert");
    }

    /// Honest delegated redeem: u1 spends victim's allowance and the Manager burns
    /// victim's shares. u1's own shares stay put. A caller with no shares can still
    /// redeem on the owner's behalf, and the owner can redeem for themselves.
    function test_patched_delegatedRedeemBurnsOwnerShares() public {
        Manager manager = new Manager();
        YToken ytoken = new YToken(address(0xA55E7), address(manager));
        Actor victim = new Actor();
        Actor u1 = new Actor();
        address receiver = address(0xBEEF);

        ytoken.mintShares(address(victim), VICTIM_SHARES);
        ytoken.mintShares(address(u1), U1_SHARES);

        victim.exec(address(ytoken), abi.encodeWithSelector(YToken.approve.selector, address(u1), REDEEM));
        u1.exec(
            address(ytoken),
            abi.encodeWithSelector(YToken.redeem.selector, REDEEM, receiver, address(victim))
        );

        assertEq(ytoken.balanceOf(address(victim)), VICTIM_SHARES - REDEEM, "owner shares burned");
        assertEq(ytoken.balanceOf(address(u1)), U1_SHARES, "caller shares untouched");
        assertEq(ytoken.allowance(address(victim), address(u1)), 0, "allowance spent");
        assertEq(ytoken.totalSupply(), VICTIM_SHARES + U1_SHARES - REDEEM, "supply reduced by redeem");

        // DoS case from the finding: caller holds no shares. Delegated redeem now succeeds.
        YToken ytoken2 = new YToken(address(0xA55E7), address(manager));
        Actor victim2 = new Actor();
        Actor caller = new Actor();
        ytoken2.mintShares(address(victim2), VICTIM_SHARES);
        victim2.exec(address(ytoken2), abi.encodeWithSelector(YToken.approve.selector, address(caller), REDEEM));
        caller.exec(
            address(ytoken2),
            abi.encodeWithSelector(YToken.redeem.selector, REDEEM, receiver, address(victim2))
        );
        assertEq(ytoken2.balanceOf(address(victim2)), VICTIM_SHARES - REDEEM, "zero-share caller still redeems owner");
        assertEq(ytoken2.balanceOf(address(caller)), 0, "caller still holds none");

        // Owner redeeming their own shares still works.
        victim.exec(
            address(ytoken),
            abi.encodeWithSelector(YToken.redeem.selector, REDEEM, address(victim), address(victim))
        );
        assertEq(ytoken.balanceOf(address(victim)), 0, "owner self-redeem burns remaining shares");
        assertEq(ytoken.balanceOf(address(u1)), U1_SHARES, "u1 still untouched after owner self-redeem");
    }
}
