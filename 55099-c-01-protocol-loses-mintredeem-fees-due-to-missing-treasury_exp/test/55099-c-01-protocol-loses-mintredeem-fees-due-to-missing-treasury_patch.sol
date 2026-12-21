// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched BeraBitcoin: custodianMint mints the fee to `treasury`, and redeem
// transfers the fee there and burns only the net. `treasury` is the token
// itself, because this file's Exploit still deploys `new BeraBitcoin()` with
// no address argument. BeraBitcoinFixed, Treasury, User, and Exploit are unchanged.
import "../patch/src/test/55099-c-01-protocol-loses-mintredeem-fees-due-to-missing-treasury.sol";

// The control (fees are burned or never minted on the original code) is
// test/55099-c-01-protocol-loses-mintredeem-fees-due-to-missing-treasury_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55099PatchTest is Test {
    /// Same run, patched token: both fees are held by the token, so the run's
    /// check that nothing was retained reverts and the transaction rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BeraBitcoin token = e.token();
        assertEq(token.treasury(), address(token), "treasury");

        vm.expectRevert(bytes("fee sitting in token contract"));
        e.run();

        assertEq(token.totalSupply(), 0, "rolled back");
        assertEq(token.balanceOf(address(e.user())), 0, "user unchanged");
        assertEq(token.balanceOf(address(e.treasury())), 0, "external treasury unchanged");
        assertEq(token.balanceOf(address(token)), 0, "no fee left behind by the reverted run");

        e.seedUser();
        e.doRedeem();
        e.readRedeemFee();
        e.doMint();
        e.readMintFee();

        assertEq(e.redeemFeeBurned(), 100 ether, "redeem fee size");
        assertEq(e.mintFeeLost(), 100 ether, "mint fee size");
        assertEq(e.treasuryBalance(), 0, "exploit Treasury was not the recipient");
        assertEq(e.contractBalance(), 200 ether, "both fees held by the token");
        assertEq(token.balanceOf(address(e.user())), 900 ether, "user got the net mint");
        assertEq(token.totalSupply(), 1100 ether, "1000 net minted plus 200 fees");
        assertEq(token.lastBurned() - token.lastNet(), 100 ether, "redeem fee not burned");
        assertEq(token.balanceOf(address(token)), token.totalSupply() - token.balanceOf(address(e.user())), "fee is the rest of supply");

        emit log_named_uint("patched token fee balance", e.contractBalance());
        emit log_named_uint("patched user balance", token.balanceOf(address(e.user())));
        emit log_named_uint("patched total supply", token.totalSupply());
    }

    /// An honest mint and redeem at the same 10% rate keeps each fee and pays the net.
    function test_patched_mintAndRedeemKeepTheFee() public {
        BeraBitcoin token = new BeraBitcoin();
        uint256 gross = 1000 ether;
        uint256 fee = (gross * token.mintFeeRate()) / token.BASE_RATE();
        assertEq(fee, 100 ether, "10 percent");
        assertEq((gross * token.redeemFeeRate()) / token.BASE_RATE(), fee, "same redeem fee");
        assertEq(token.treasury(), address(token), "treasury");

        token.seed(address(this), gross);
        token.redeem(gross, "bc1q-honest");
        assertEq(token.balanceOf(address(this)), 0, "redeemer paid the gross");
        assertEq(token.balanceOf(address(token)), fee, "redeem fee kept");
        assertEq(token.totalSupply(), fee, "burned only the net");
        assertEq(token.lastBurned(), gross, "gross recorded");
        assertEq(token.lastNet(), gross - fee, "net recorded");

        token.custodianMint(address(this), gross);
        assertEq(token.lastMinted(), gross - fee, "minted the net");
        assertEq(token.balanceOf(address(this)), gross - fee, "minter received the net");
        assertEq(token.balanceOf(address(token)), fee + fee, "mint fee kept too");
        assertEq(token.totalSupply(), gross + fee, "supply is the net mint plus both fees");

        emit log_named_uint("honest fee balance", token.balanceOf(address(token)));
        emit log_named_uint("honest minter balance", token.balanceOf(address(this)));
    }
}
