// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: _safeTokenTransfer returns false when force swallows a revert,
// and liquidate adds tv only when that call returns true (Gearbox commit 0870705).
import "../patch/src/test/28208-using-tokens-with-whitelist-function-mixbytes-none-gearbox-p.sol";

// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28208-using-tokens-with-whitelist-function-mixbytes-none-gearbox-p_exp.sol.
contract Finding28208PatchTest is Test {
    /// Same attack, patched manager: the quote stays 0, so run()'s require that
    /// the liquidator was charged 1,000 reverts and no DAI is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.underlying().balanceOf(address(e)), 2_000 ether, "seed");
        assertEq(e.underlying().balanceOf(address(e.manager())), 0, "manager starts empty");

        vm.expectRevert(bytes("totalValue ignored the failed transfer"));
        e.run();

        assertEq(e.underlying().balanceOf(address(e.manager())), 0, "manager was not paid");
        assertEq(e.underlying().balanceOf(address(e)), 2_000 ether, "liquidator not charged");
        assertEq(e.wl().balanceOf(address(e.wlAccount())), 0, "mint rolled back");
        assertEq(e.wl().balanceOf(address(e)), 0, "liquidator received none");
        assertEq(e.charged(), 0, "no quote stored");
    }

    /// A successful transfer still quotes tv and delivers amount-1. A blocked
    /// whitelist token quotes 0 and pulls no DAI; force=false still reverts.
    function test_patched_quoteMatchesTokensThatMoved() public {
        Underlying u = new Underlying();
        WhitelistToken wl = new WhitelistToken();
        PlainToken plain = new PlainToken();
        CreditAccount wlAccount = new CreditAccount();
        CreditAccount plainAccount = new CreditAccount();
        CreditManager m = new CreditManager(u);
        wlAccount.setManager(address(m));
        plainAccount.setManager(address(m));
        u.mint(address(this), 2_000 ether);
        u.approve(address(m), 2_000 ether);
        wl.mint(address(wlAccount), 1_000 ether);
        plain.mint(address(plainAccount), 1_000 ether);

        uint256 quoted = m.liquidate(address(wlAccount), address(wl), address(this), 1_000 ether, 1_000 ether, true);
        assertEq(quoted, 0, "failed transfer quotes 0");
        assertEq(m.totalValue(), 0, "totalValue stays 0");
        assertEq(wl.balanceOf(address(wlAccount)), 1_000 ether, "whitelist tokens stay");
        assertEq(wl.balanceOf(address(this)), 0, "liquidator received none");
        assertEq(u.balanceOf(address(m)), 0, "no DAI pulled for the blocked token");
        assertEq(u.balanceOf(address(this)), 2_000 ether, "liquidator DAI unchanged");

        vm.expectRevert(bytes("CM_TRANSFER_FAILED"));
        m.liquidate(address(wlAccount), address(wl), address(this), 1_000 ether, 1_000 ether, false);
        assertEq(u.balanceOf(address(m)), 0, "reverted liquidation pulled nothing");
        assertEq(wl.balanceOf(address(wlAccount)), 1_000 ether, "tokens still on the account");

        quoted = m.liquidate(address(plainAccount), address(plain), address(this), 1_000 ether, 1_000 ether, true);
        assertEq(quoted, 1_000 ether, "successful transfer quotes tv");
        assertEq(m.totalValue(), 1_000 ether, "totalValue stored");
        assertEq(plain.balanceOf(address(this)), 1_000 ether - 1, "amount-1 delivered");
        assertEq(plain.balanceOf(address(plainAccount)), 1, "1 wei dust");
        assertEq(u.balanceOf(address(m)), 1_000 ether, "DAI matches tokens received");
        assertEq(u.balanceOf(address(this)), 1_000 ether, "liquidator paid 1,000 DAI");
    }
}
