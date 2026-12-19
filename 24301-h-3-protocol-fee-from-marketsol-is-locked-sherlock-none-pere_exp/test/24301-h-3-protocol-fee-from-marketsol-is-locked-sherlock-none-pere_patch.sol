// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimFee pays
// factory().owner(), and MarketFactory.fund is removed, the fix Perennial shipped
// in equilibria-xyz/perennial-v2#79. The Exploit still sends fund(IMarket); it
// reaches that selector through IMarketFactoryV1 because the patched factory no
// longer declares it.
import "../patch/src/test/24301-h-3-protocol-fee-from-marketsol-is-locked-sherlock-none-pere.sol";

// Patch verification for finding 24301 (protocol fee locked in MarketFactory).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/24301-h-3-protocol-fee-from-marketsol-is-locked-sherlock-none-pere_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding24301PatchTest is Test {
    /// Same attack, patched factory: fund() is gone, so run() reverts before any
    /// token moves. The 250 TOK stays escrowed on the market and the fee stays accrued.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.factory().owner(), address(e), "deployer is the factory owner");
        assertEq(e.token().balanceOf(address(e.market())), e.FEE(), "setup: market escrows the fee");
        assertEq(e.market().protocolFee(), e.FEE(), "setup: fee accrued");
        assertEq(e.token().balanceOf(address(e.factory())), 0, "setup: factory empty");
        assertEq(e.token().balanceOf(e.TREASURY()), 0, "setup: treasury empty");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(e.token().balanceOf(address(e.market())), e.FEE(), "market still holds the fee");
        assertEq(e.market().protocolFee(), e.FEE(), "fee still accrued");
        assertEq(e.token().balanceOf(address(e.factory())), 0, "factory did not receive the fee");
        assertEq(e.token().balanceOf(e.TREASURY()), 0, "treasury unchanged");
        emit log_named_uint("market TOK", e.token().balanceOf(address(e.market())));
        emit log_named_uint("factory TOK", e.token().balanceOf(address(e.factory())));
        emit log_named_uint("protocolFee", e.market().protocolFee());
    }

    /// The factory owner claims the protocol fee directly from the market. A stranger's
    /// claimFee, and a call to the removed fund selector, leave the 250 TOK where it is.
    function test_patched_ownerClaimsProtocolFee() public {
        Token18 token = new Token18();
        Market market = new Market(address(token));
        MarketFactory factory = new MarketFactory(address(0x2222));
        market.bind(address(factory), address(0x3333), address(0x4444), 250e18);
        factory.register(address(market));
        token.mint(address(market), 250e18);

        assertEq(factory.owner(), address(this), "deployer is the owner");
        assertEq(token.balanceOf(address(factory)), 0, "factory starts empty");

        vm.prank(address(0xB0B));
        market.claimFee();
        assertEq(token.balanceOf(address(0xB0B)), 0, "stranger received nothing");
        assertEq(token.balanceOf(address(market)), 250e18, "stranger left the escrow");
        assertEq(market.protocolFee(), 250e18, "stranger did not clear the fee");
        assertEq(token.balanceOf(address(factory)), 0, "stranger did not pay the factory");

        (bool ok,) = address(factory).call(abi.encodeWithSignature("fund(address)", address(market)));
        assertFalse(ok, "fund is gone");
        assertEq(token.balanceOf(address(market)), 250e18, "fund did not move the escrow");
        assertEq(token.balanceOf(address(factory)), 0, "fund did not pay the factory");
        assertEq(market.protocolFee(), 250e18, "fund did not clear the fee");

        market.claimFee();
        assertEq(token.balanceOf(address(this)), 250e18, "owner received the protocol fee");
        assertEq(token.balanceOf(address(factory)), 0, "factory never held the fee");
        assertEq(token.balanceOf(address(market)), 0, "market paid the fee out");
        assertEq(market.protocolFee(), 0, "accrued fee was cleared");

        market.claimFee();
        assertEq(token.balanceOf(address(this)), 250e18, "second claim pays nothing");
        assertEq(market.protocolFee(), 0, "fee stays cleared");
        emit log_named_uint("owner TOK", token.balanceOf(address(this)));
        emit log_named_uint("factory TOK", token.balanceOf(address(factory)));
    }
}
