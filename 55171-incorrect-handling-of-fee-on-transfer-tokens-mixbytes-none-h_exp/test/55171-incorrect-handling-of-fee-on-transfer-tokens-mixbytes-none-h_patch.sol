// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched LOB.receiveTokens: the nominal-credit path reverts unless the balance
// rose by `amount`. MixBytes' Hanji fix (_safeTransferFromWithBalanceCheck).
// The measureDelta branch is unchanged. The control is the original test.
import "../patch/src/test/55171-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-h.sol";

contract Finding55171PatchTest is Test {
    address internal constant HONEST = address(0xA11CE);

    /// Same Exploit.run() against the patched book. The 1000 pull delivers 900,
    /// receiveTokens reverts, and the honest 1000 stays in the book.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken token = e.token();
        LOB lob = e.lob();

        uint256 attackerBefore = token.balanceOf(address(e));
        uint256 bookBefore = token.balanceOf(address(lob));
        uint256 honestCredit = lob.credit(HONEST);

        vm.expectRevert(bytes("fee-on-transfer"));
        e.run();

        assertEq(token.balanceOf(address(e)), attackerBefore, "attacker unmoved");
        assertEq(token.balanceOf(address(lob)), bookBefore, "book unmoved");
        assertEq(lob.credit(HONEST), honestCredit, "honest credit");
        assertEq(bookBefore, honestCredit, "honest credit fully backed");
        assertEq(lob.credit(address(e)), 0, "no attacker credit");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(attackerBefore, 1_000 ether, "attacker still holds 1000");
        assertEq(bookBefore, 1_000 ether, "book still holds 1000");
        console2.log("patched attacker", attackerBefore);
        console2.log("patched book", bookBefore);
        console2.log("patched honest credit", honestCredit);
    }

    /// A pull whose balance increase equals `amount` is credited and can be
    /// withdrawn, and a pre-seeded honest credit of 1000 stays backed throughout.
    /// This token pays its fee to `feeTo`. Pointing `feeTo` at the book makes a
    /// 1000 pull increase the book's balance by 1000 (900 plus the 100 fee).
    function test_patched_exactDeliveryCreditsAndWithdraws() public {
        uint64 nonce = vm.getNonce(address(this));
        address predictedLob = vm.computeCreateAddress(address(this), nonce + 1);
        FeeToken token = new FeeToken(predictedLob);
        LOB lob = new LOB(token, false);
        assertEq(address(lob), predictedLob, "fee recipient is the book");
        assertFalse(lob.measureDelta(), "nominal-credit path");

        token.mint(address(lob), 1_000 ether);
        lob.seed(HONEST, 1_000 ether);

        token.mint(address(this), 1_000 ether);
        token.approve(address(lob), 1_000 ether);
        lob.receiveTokens(address(this), 1_000 ether);

        assertEq(lob.credit(address(this)), 1_000 ether, "depositor credited 1000");
        assertEq(lob.credit(HONEST), 1_000 ether, "honest credit untouched");
        assertEq(token.balanceOf(address(lob)), 2_000 ether, "book holds both credits");

        lob.withdraw(address(this), 1_000 ether);
        assertEq(token.balanceOf(address(this)), 1_000 ether, "depositor withdrawn");
        assertEq(lob.credit(address(this)), 0, "depositor credit cleared");
        assertEq(token.balanceOf(address(lob)), 1_000 ether, "honest tokens remain");
        assertEq(lob.credit(HONEST), 1_000 ether, "honest credit remains");

        vm.prank(HONEST);
        lob.withdraw(HONEST, 1_000 ether);
        assertEq(token.balanceOf(HONEST), 1_000 ether, "honest paid in full");
        assertEq(lob.credit(HONEST), 0, "honest credit cleared");
        assertEq(token.balanceOf(address(lob)), 0, "book empty");
        console2.log("exact delivery withdrawn", token.balanceOf(address(this)));
        console2.log("honest withdrawn", token.balanceOf(HONEST));
    }
}
