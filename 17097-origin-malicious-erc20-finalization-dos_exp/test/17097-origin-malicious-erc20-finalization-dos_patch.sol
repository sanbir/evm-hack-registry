// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OriginMarketplace.finalize()
// no longer calls the offer's currency. It credits the payout to owed[currency][recipient]
// and marks the offer finalized; the recipient pulls the tokens later with withdraw(token).
import "../patch/src/test/17097-origin-malicious-erc20-finalization-dos.sol";

/// A plain ERC20 stand-in for an honest offer currency.
contract HonestToken is IERC20Arbitrary {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

// Patch verification for finding 17097 (Origin: arbitrary ERC20 can block offer finalization).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/17097-origin-malicious-erc20-finalization-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract MaliciousCurrencyFinalizationPatchTest is Test {
    address constant SELLER = address(0xA11CE);

    /// Same attack, patched marketplace: finalize() with the malicious currency succeeds, so
    /// run()'s "finalization must fail" branch reverts and the DoS is never confirmed. The same
    /// offer then settles when finalized directly.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        OriginMarketplace marketplace = exploit.marketplace();
        MaliciousERC20 malicious = exploit.malicious();

        vm.expectRevert(bytes("malicious currency did not block finalization"));
        exploit.run();

        assertFalse(exploit.finalizationBlocked(), "finalization was not blocked");
        assertFalse(exploit.confirmed(), "DoS invariant not reached");

        // The offer the attacker could freeze on the original code now settles.
        vm.prank(SELLER);
        marketplace.makeOffer(address(malicious), 100);
        vm.prank(SELLER);
        marketplace.finalize();
        assertTrue(marketplace.finalized(), "offer with malicious currency finalizes");
        assertEq(marketplace.owed(address(malicious), SELLER), 100, "payout recorded, not pushed");
    }

    /// An honest offer still settles and the recipient receives the full value.
    function test_patched_honestOfferSettlesAndPays() public {
        OriginMarketplace marketplace = new OriginMarketplace();
        HonestToken token = new HonestToken();
        token.mint(address(marketplace), 100); // escrowed offer funds

        marketplace.makeOffer(address(token), 100);
        vm.prank(SELLER);
        marketplace.finalize();
        assertTrue(marketplace.finalized(), "finalized");
        assertEq(marketplace.owed(address(token), SELLER), 100, "payout credited");
        assertEq(token.balanceOf(SELLER), 0, "nothing pushed during finalize");

        vm.prank(SELLER);
        marketplace.withdraw(address(token));
        assertEq(token.balanceOf(SELLER), 100, "seller paid in full");
        assertEq(token.balanceOf(address(marketplace)), 0, "escrow released");
        assertEq(marketplace.owed(address(token), SELLER), 0, "claim consumed");

        vm.prank(SELLER);
        marketplace.withdraw(address(token)); // a second pull pays nothing
        assertEq(token.balanceOf(SELLER), 100, "no double payout");
    }

    /// A malicious currency can only block the withdrawal of its own (worthless) payout;
    /// finalization and payouts in other currencies are unaffected.
    function test_patched_maliciousCurrencyOnlyBlocksItsOwnPayout() public {
        OriginMarketplace marketplace = new OriginMarketplace();
        MaliciousERC20 malicious = new MaliciousERC20();
        HonestToken token = new HonestToken();
        token.mint(address(marketplace), 50);

        marketplace.makeOffer(address(token), 50);
        vm.prank(SELLER);
        marketplace.finalize();

        marketplace.makeOffer(address(malicious), 100);
        vm.prank(SELLER);
        marketplace.finalize();
        assertTrue(marketplace.finalized(), "finalized despite malicious currency");

        vm.expectRevert(bytes("malicious currency blocks transfer"));
        vm.prank(SELLER);
        marketplace.withdraw(address(malicious));
        assertEq(marketplace.owed(address(malicious), SELLER), 100, "malicious claim untouched");

        vm.prank(SELLER);
        marketplace.withdraw(address(token));
        assertEq(token.balanceOf(SELLER), 50, "honest-currency payout unaffected");
    }
}
