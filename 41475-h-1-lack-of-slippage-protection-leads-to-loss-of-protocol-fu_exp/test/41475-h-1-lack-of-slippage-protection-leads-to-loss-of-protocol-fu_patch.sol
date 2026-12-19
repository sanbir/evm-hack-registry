// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: redeemEarly still uses router minimums of 0, then reverts unless the
// RA received is at least the issuance preview Cork checks as amountOutMin.
// The control is the PoC's own test on the original file.
import "../patch/src/test/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu.sol";

contract EarlyRedeemSlippagePatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.pool().issuedRa(), 2_000 ether, "issued");
        assertEq(e.pool().lpOf(address(e.vault())), 1_000 ether, "setup lp");
        assertEq(e.ct().balanceOf(address(e.attacker())), 18_000 ether, "setup ct");
        assertEq(e.vault().raGot(), 0, "setup ra");

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        e.run();

        assertEq(e.pool().lpOf(address(e.vault())), 1_000 ether, "lp kept");
        assertEq(e.pool().lpSupply(), 2_000 ether, "supply kept");
        assertEq(e.pool().raReserve(), 2_000 ether, "ra reserve");
        assertEq(e.pool().ctReserve(), 2_000 ether, "ct reserve");
        assertEq(e.vault().raGot(), 0, "nothing booked");
        assertEq(e.ra().balanceOf(address(e.vault())), 0, "vault ra");
        assertEq(e.ct().balanceOf(address(e.attacker())), 18_000 ether, "no ct profit");
        assertEq(e.ct().balanceOf(address(e.attacker())) - 18_000 ether, 0, "profit");
    }

    function test_patched_unskewedRedeemReturns1500Ra() public {
        Token ra = new Token("RA");
        Token ct = new Token("CT");
        Pool pool = new Pool(ra, ct);
        Router router = new Router(pool);
        pool.setRouter(address(router));
        Vault vault = new Vault(pool, router);
        ra.mint(address(pool), 2_000 ether);
        ct.mint(address(pool), 2_000 ether);
        router.seed(address(vault), address(0xBEEF));

        assertEq(pool.issuedRa(), 2_000 ether, "issued");
        vault.redeemEarly();

        assertEq(vault.raGot(), 1_500 ether, "fair redeem");
        assertEq(ra.balanceOf(address(vault)), 1_500 ether, "ra paid");
        assertEq(ct.balanceOf(address(vault)), 0, "ct sold");
        assertEq(pool.lpOf(address(vault)), 0, "lp burned");
        assertEq(pool.lpOf(address(0xBEEF)), 1_000 ether, "other lp");
    }
}
